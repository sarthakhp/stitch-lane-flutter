import 'dart:convert';
import 'dart:io' show File, SocketException;
import 'package:googleai_dart/googleai_dart.dart' hide File;
import '../../constants/gemini_prompts.dart';
import '../../utils/app_logger.dart';
import 'ai_chat_config.dart';
import 'ai_gateway/ai_gateway.dart';
import 'ai_gateway/usage_event.dart';
import 'ai_gateway/wallet_worker_client.dart';

class GeminiService {
  /// Pick the right MIME type for the inline audio blob. Gemini's
  /// generateContent rejects requests whose declared mimeType doesn't match
  /// the actual bytes — historically this method hardcoded audio/m4a which
  /// broke the WAV files coming out of the streaming voice input pipeline.
  static String _mimeForAudioPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.mp3')) return 'audio/mp3';
    if (lower.endsWith('.aac')) return 'audio/aac';
    if (lower.endsWith('.flac')) return 'audio/flac';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    return 'audio/m4a';
  }

  static GenerationConfig _buildGenerationConfig(String modelName) {
    if (modelName.startsWith('gemini-3')) {
      AppLogger.info('GenerationConfig: model=$modelName, thinkingLevel=MINIMAL');
      return const GenerationConfig(
        thinkingConfig: ThinkingConfig(thinkingLevel: ThinkingLevel.minimal),
      );
    }
    AppLogger.info('GenerationConfig: model=$modelName, thinkingBudget=0');
    return const GenerationConfig(
      thinkingConfig: ThinkingConfig(thinkingBudget: 0),
    );
  }

  static Future<String?> transcribeAudio(
    String audioFilePath, {
    String? systemInstruction,
    String? transcriptionPrompt,
    String modelName = defaultAiFormattingModel,
  }) async {
    try {
      AppLogger.info('Starting audio transcription for: $audioFilePath');

      final audioFile = File(audioFilePath);
      if (!await audioFile.exists()) {
        AppLogger.error('Audio file not found: $audioFilePath');
        throw Exception('Audio file not found');
      }

      final audioBytes = await audioFile.readAsBytes();
      AppLogger.info('Audio file size: ${audioBytes.length} bytes');

      final audioBase64 = base64Encode(audioBytes);

      final system = systemInstruction ?? GeminiPrompts.systemInstruction;
      final prompt = transcriptionPrompt ?? GeminiPrompts.transcriptionPrompt;

      final mimeType = _mimeForAudioPath(audioFilePath);
      final response = await _generateContentWithRecording(
        modelName: modelName,
        request: GenerateContentRequest(
          systemInstruction: Content(
            parts: [TextPart(system)],
          ),
          contents: [
            Content.user([
              TextPart(prompt),
              InlineDataPart(Blob(mimeType: mimeType, data: audioBase64)),
            ]),
          ],
          generationConfig: _buildGenerationConfig(modelName),
        ),
        callerTag: UsageCallerTags.transcription,
        kind: UsageKind.multimodal,
      );

      final transcription = response.text;
      AppLogger.info('Response: $transcription');

      if (transcription == null || transcription.isEmpty) {
        AppLogger.warning('Gemini returned empty transcription');
        return null;
      }

      AppLogger.info('Transcription successful: ${transcription.length} characters');
      return transcription;
    } on SocketException catch (e) {
      AppLogger.error('Network error during transcription', e);
      throw Exception('No internet connection. Please check your network');
    } catch (e) {
      AppLogger.error('Unexpected error during transcription', e);
      throw Exception('Transcription failed: $e');
    }
  }

  static Future<String?> formatTranscription(
    String rawText, {
    String? systemInstruction,
    String? formattingPrompt,
    String? modelName,
  }) async {
    modelName ??= defaultAiFormattingModel;
    try {
      AppLogger.info('Formatting transcription (${rawText.length} chars)');
      AppLogger.info('Formatting INPUT:\n$rawText');

      final system = systemInstruction ?? GeminiPrompts.formattingSystemInstruction;
      final prompt = formattingPrompt ?? GeminiPrompts.formattingPrompt;

      final response = await _generateContentWithRecording(
        modelName: modelName,
        request: GenerateContentRequest(
          systemInstruction: Content(
            parts: [TextPart(system)],
          ),
          contents: [
            Content.user([
              TextPart('$prompt\n\nINPUT:\n$rawText'),
            ]),
          ],
          generationConfig: _buildGenerationConfig(modelName),
        ),
        callerTag: UsageCallerTags.transcriptFormat,
        kind: UsageKind.chat,
      );

      final formatted = response.text;

      if (formatted == null || formatted.isEmpty) {
        AppLogger.warning('Gemini returned empty formatting result');
        return null;
      }

      AppLogger.info('Formatting OUTPUT:\n$formatted');
      return formatted;
    } on SocketException catch (e) {
      AppLogger.error('Network error during formatting', e);
      throw Exception('No internet connection. Please check your network');
    } catch (e) {
      AppLogger.error('Formatting failed', e);
      throw Exception('Formatting failed: $e');
    }
  }

  /// One-shot structured generation: sends [prompt] + [input] and returns the
  /// model's response decoded as JSON (constrained by [schema] via response
  /// schema). Returns null on empty output, malformed JSON, or any error — the
  /// caller is expected to fall back gracefully (e.g. keep the raw transcript),
  /// so a bad extraction never loses the user's words.
  static Future<Map<String, dynamic>?> generateStructured({
    required String systemInstruction,
    required String prompt,
    required String input,
    required Map<String, dynamic> schema,
    String? modelName,
    String callerTag = UsageCallerTags.transcriptFormat,
  }) async {
    modelName ??= defaultAiFormattingModel;
    try {
      final response = await _generateContentWithRecording(
        modelName: modelName,
        request: GenerateContentRequest(
          systemInstruction: Content(parts: [TextPart(systemInstruction)]),
          contents: [
            Content.user([TextPart('$prompt\n\nINPUT:\n$input')]),
          ],
          generationConfig: _buildJsonGenerationConfig(modelName, schema),
        ),
        callerTag: callerTag,
        kind: UsageKind.chat,
      );

      final text = response.text;
      if (text == null || text.trim().isEmpty) {
        AppLogger.warning('generateStructured: empty response');
        return null;
      }
      final decoded = jsonDecode(_stripCodeFences(text));
      return decoded is Map<String, dynamic> ? decoded : null;
    } on SocketException catch (e) {
      // Bubble up so the UI can show the offline message; audio is already
      // saved, so nothing is lost either way.
      AppLogger.error('Network error during structured generation', e);
      throw Exception('No internet connection. Please check your network');
    } catch (e) {
      AppLogger.error('Structured generation failed (caller will fall back)', e);
      return null;
    }
  }

  /// Like [_buildGenerationConfig] but adds JSON-mode output bound to [schema].
  static GenerationConfig _buildJsonGenerationConfig(
    String modelName,
    Map<String, dynamic> schema,
  ) {
    final thinking = modelName.startsWith('gemini-3')
        ? const ThinkingConfig(thinkingLevel: ThinkingLevel.minimal)
        : const ThinkingConfig(thinkingBudget: 0);
    return GenerationConfig(
      thinkingConfig: thinking,
      responseMimeType: 'application/json',
      responseSchema: schema,
    );
  }

  /// Defensive: strip a ```json … ``` fence if the model wraps its JSON despite
  /// JSON mode. Returns the inner payload, or the input unchanged.
  static String _stripCodeFences(String s) {
    final t = s.trim();
    if (!t.startsWith('```')) return t;
    final firstNl = t.indexOf('\n');
    if (firstNl == -1) return t;
    var body = t.substring(firstNl + 1);
    if (body.endsWith('```')) body = body.substring(0, body.length - 3);
    return body.trim();
  }

  /// Wraps a Worker `/chat` call with a stopwatch and emits
  /// a [UsageEvent] on both success and failure (then rethrows). Token counts
  /// are extracted from the `usageMetadata` field of [googleai_dart]'s
  /// `GenerateContentResponse`, normalized to nullable ints — the gateway's
  /// pricing path handles missing values.
  static Future<GenerateContentResponse> _generateContentWithRecording({
    required String modelName,
    required GenerateContentRequest request,
    required String callerTag,
    required UsageKind kind,
  }) async {
    AiGateway.instance.checkEnabled();
    final sw = Stopwatch()..start();
    try {
      // Routed through the wallet Worker: it holds the Gemini key and
      // deducts the real cost server-side, so the app ships no key.
      final body = request.toJson();
      final workerResponse = await WalletWorkerClient.instance.chat(
        WorkerChatRequest(
          model: modelName,
          contents: (body['contents'] as List).cast<Map<String, dynamic>>(),
          systemInstruction: body['systemInstruction'] as Map<String, dynamic>?,
          generationConfig: body['generationConfig'] as Map<String, dynamic>?,
        ),
      );
      final response =
          GenerateContentResponse.fromJson(workerResponse.geminiResponse);
      sw.stop();
      final u = response.usageMetadata;
      await AiGateway.instance.recorder.recordCall(
        callerTag: callerTag,
        provider: UsageProvider.gemini,
        model: modelName,
        kind: kind,
        inputTokens: u?.promptTokenCount,
        outputTokens: u?.candidatesTokenCount,
        totalTokens: u?.totalTokenCount,
        durationMs: sw.elapsedMilliseconds,
      );
      return response;
    } catch (e) {
      sw.stop();
      final code = e is SocketException ? 'network' : 'error';
      await AiGateway.instance.recorder.recordCall(
        callerTag: callerTag,
        provider: UsageProvider.gemini,
        model: modelName,
        kind: kind,
        durationMs: sw.elapsedMilliseconds,
        errorCode: code,
      );
      rethrow;
    }
  }
}
