import 'package:langchain/langchain.dart';

import '../../../backend/repositories/ai_usage_repository.dart';
import 'ai_kill_switch.dart';
import '../../../utils/app_logger.dart';
import 'gemini_rest_serializer.dart';
import 'gemini_stream.dart';
import 'usage_event.dart';
import 'usage_recorder.dart';
import 'wallet_worker_client.dart';

/// Thrown by [AiGateway.checkEnabled] when the remote kill switch has
/// disabled AI features. Call sites should catch this and show the same
/// "AI temporarily unavailable" affordance, rather than letting it surface
/// as a generic network/provider error.
class AiDisabledException implements Exception {
  const AiDisabledException();

  @override
  String toString() => 'AiDisabledException: AI features are currently disabled';
}

/// Single entry point for every external AI provider call in the app.
///
/// **Phase 1 (this file's current state):** the gateway exposes the
/// [UsageRecorder] so call sites can opt-in to instrumentation without
/// changing their SDK code. Adapters that actually own the SDK call (so
/// callers never touch `ChatGoogleGenerativeAI` / `GoogleAIClient` / `http`
/// directly) land in phase 2 as we migrate each existing call site.
///
/// At that point, methods like:
///
///   `Future<ChatResult> chatInvoke(ChatInvokeRequest req)`
///   `Future<MultimodalResult> multimodalGenerate(MultimodalRequest req)`
///   `Future<String?> sttBatch(SttBatchRequest req)`
///   `InstrumentedSttSession openSttStream(...)`
///   `InstrumentedTtsSession openTtsStream(...)`
///
/// will appear here, each routing through a port → adapter, wrapped by a
/// stopwatch + [UsageRecorder.recordCall] in one shared place.
class AiGateway {
  AiGateway._();
  static final AiGateway instance = AiGateway._();

  bool _initialized = false;

  /// Call once at app boot, after SQLite is ready and before any LLM call.
  /// Currently just wires up the [UsageRecorder] with the SQLite-backed
  /// repository.
  void init({AiUsageRepository? repository}) {
    if (_initialized) return;
    UsageRecorder.init(repository ?? AiUsageRepository());
    _initialized = true;
  }

  /// Direct access to the recorder for callers that still own their SDK call
  /// but want to log usage. Phase 2 will replace most of these with full
  /// gateway methods, but exposing this now lets us start collecting data
  /// against existing code paths with minimal churn.
  UsageRecorder get recorder => UsageRecorder.instance;

  /// Whether AI features are currently allowed to run, per the remote kill
  /// switch (see [AiKillSwitch]). Every call site that invokes an AI
  /// provider directly (until the phase-2 methods above land) should check
  /// this — or call [checkEnabled] — before making the call.
  bool get isEnabled => AiKillSwitch.enabled;

  /// Throws [AiDisabledException] if the kill switch has disabled AI.
  /// Call at the top of any AI call site as a cheap pre-flight guard.
  void checkEnabled() {
    if (!isEnabled) throw const AiDisabledException();
  }

  // ---------------------------------------------------------------------------
  // Phase 2: chat through the Cloudflare wallet Worker
  // ---------------------------------------------------------------------------

  /// Streams the reply, reporting the answer text as it grows. If the stream
  /// cannot even start (an old Worker, a network hiccup), the ordinary call
  /// answers instead, so streaming never makes a request fail that would have worked.
  Future<WorkerChatResponse> _chatStreaming(
    WorkerChatRequest request,
    void Function(String answerSoFar) onPartialAnswer,
  ) async {
    final assembled = GeminiStreamAssembler();
    var gotChunk = false;
    var lastShown = '';
    try {
      await for (final chunk in WalletWorkerClient.instance.chatStream(request)) {
        gotChunk = true;
        assembled.add(chunk);
        final shown = PartialJsonString.extract(assembled.text, 'response_text');
        if (shown.isNotEmpty && shown != lastShown) {
          lastShown = shown;
          onPartialAnswer(shown);
        }
      }
    } catch (e) {
      if (gotChunk || e is WalletEmptyException || e is AiRateLimitedException) {
        rethrow;
      }
      AppLogger.warning('AiGateway: streaming unavailable ($e); using the normal call');
      return WalletWorkerClient.instance.chat(request);
    }
    return WorkerChatResponse(geminiResponse: assembled.response, newBalanceMinor: 0);
  }

  /// Sends a chat turn through the wallet Worker, which holds the real Gemini
  /// API key, enforces the wallet balance, and returns the AI response + new
  /// balance. Throws [WalletEmptyException] on 402, [AiDisabledException] if
  /// the kill switch is on.
  ///
  /// Returns the parsed [AIChatMessage] and records a [UsageEvent] locally
  /// (using the real token counts from the Worker's response) so the on-device
  /// usage dashboard stays accurate.
  Future<
      ({
        AIChatMessage message,
        int newBalanceMinor,
        ({int promptTokens, int responseTokens, int totalTokens, int cachedTokens}) usage,
      })> chatViaWorker({
    required List<ChatMessage> messages,
    required String modelName,
    required String runId,
    required List<ToolSpec> tools,
    Map<String, dynamic>? responseSchema,
    bool forceTextOnly = false,
    String thinkingLevel = 'minimal',
    String callerTag = UsageCallerTags.chat,
    ChatAudioPart? userAudio,
    void Function(String answerSoFar)? onPartialAnswer,
    Set<String>? forceToolNames,
  }) async {
    checkEnabled();

    final contents =
        GeminiRestSerializer.serializeContents(messages, audio: userAudio);
    final systemInstruction = GeminiRestSerializer.serializeSystemInstruction(messages);
    final serializedTools = forceTextOnly ? null : (tools.isNotEmpty ? GeminiRestSerializer.serializeTools(tools) : null);
    final forcing = forceToolNames != null && forceToolNames.isNotEmpty && serializedTools != null;
    final generationConfig = responseSchema == null
        ? null
        : GeminiRestSerializer.jsonGenerationConfig(
            responseSchema: responseSchema,
            modelName: modelName,
            thinkingLevel: thinkingLevel,
          );
    // Gemini rejects a forced tool call (ANY) together with a JSON reply
    // format (400); the forced reply is a function call, not JSON text.
    if (forcing) {
      generationConfig
        ?..remove('responseMimeType')
        ..remove('responseSchema');
    }

    final request = WorkerChatRequest(
      model: modelName,
      contents: contents,
      systemInstruction: systemInstruction,
      generationConfig: generationConfig,
      tools: serializedTools,
      toolConfig: forcing ? GeminiRestSerializer.forceToolCall(forceToolNames) : null,
    );

    final sw = Stopwatch()..start();
    try {
      final workerResponse = onPartialAnswer == null
          ? await WalletWorkerClient.instance.chat(request)
          : await _chatStreaming(request, onPartialAnswer);
      sw.stop();

      final usage = GeminiRestSerializer.parseUsage(workerResponse.geminiResponse);
      await recorder.recordCall(
        callerTag: callerTag,
        runId: runId,
        provider: UsageProvider.gemini,
        model: modelName,
        kind: UsageKind.chat,
        inputTokens: usage.promptTokens,
        outputTokens: usage.responseTokens,
        totalTokens: usage.totalTokens,
        durationMs: sw.elapsedMilliseconds,
      );

      final message = GeminiRestSerializer.parseResponse(workerResponse.geminiResponse);
      return (
        message: message,
        newBalanceMinor: workerResponse.newBalanceMinor,
        usage: usage,
      );
    } catch (e) {
      sw.stop();
      if (e is! WalletEmptyException) {
        await recorder.recordCall(
          callerTag: callerTag,
          runId: runId,
          provider: UsageProvider.gemini,
          model: modelName,
          kind: UsageKind.chat,
          durationMs: sw.elapsedMilliseconds,
          errorCode: e is WalletEmptyException ? 'wallet_empty' : 'error',
        );
      }
      rethrow;
    }
  }
}
