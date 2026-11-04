import 'package:langchain/langchain.dart';

import '../ai_chat_models.dart';
import '../ai_gateway/ai_gateway.dart';
import '../ai_gateway/gemini_rest_serializer.dart';
import '../ai_gateway/usage_event.dart';

/// One model turn: text and/or tool calls, plus what it cost in tokens.
class GenieModelReply {
  final AIChatMessage message;
  final AiTokenUsage usage;
  const GenieModelReply(this.message, this.usage);
}

/// The only thing the agent needs from an LLM. The real implementation goes
/// through the wallet Worker; tests plug in a scripted one.
abstract class GenieModel {
  Future<GenieModelReply> generate({
    required List<ChatMessage> messages,
    required List<ToolSpec> tools,
    Map<String, dynamic>? responseSchema,
    required String runId,
    bool forceTextOnly = false,
    ChatAudioPart? userAudio,
    void Function(String answerSoFar)? onPartialAnswer,

    /// When set, the model must answer with a call to one of these tools.
    Set<String>? forceToolNames,
  });
}

/// Production model: Gemini via [AiGateway.chatViaWorker] (billing, usage
/// recording and the kill switch all live there).
class GatewayGenieModel implements GenieModel {
  final String modelName;
  final String thinkingLevel;
  final String callerTag;
  final Duration perCallTimeout;

  const GatewayGenieModel({
    required this.modelName,
    this.thinkingLevel = 'minimal',
    this.callerTag = UsageCallerTags.chat,
    this.perCallTimeout = const Duration(seconds: 30),
  });

  @override
  Future<GenieModelReply> generate({
    required List<ChatMessage> messages,
    required List<ToolSpec> tools,
    Map<String, dynamic>? responseSchema,
    required String runId,
    bool forceTextOnly = false,
    ChatAudioPart? userAudio,
    void Function(String answerSoFar)? onPartialAnswer,
    Set<String>? forceToolNames,
  }) async {
    final r = await AiGateway.instance
        .chatViaWorker(
          messages: messages,
          modelName: modelName,
          runId: runId,
          tools: tools,
          responseSchema: responseSchema,
          forceTextOnly: forceTextOnly,
          thinkingLevel: thinkingLevel,
          callerTag: callerTag,
          userAudio: userAudio,
          onPartialAnswer: onPartialAnswer,
          forceToolNames: forceToolNames,
        )
        .timeout(perCallTimeout);
    return GenieModelReply(
      r.message,
      AiTokenUsage(
        cachedTokens: r.usage.cachedTokens,
        promptTokens: r.usage.promptTokens,
        responseTokens: r.usage.responseTokens,
        totalTokens: r.usage.totalTokens,
      ),
    );
  }
}
