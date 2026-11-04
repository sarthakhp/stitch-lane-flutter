import 'dart:convert';
import 'dart:io';

import 'package:langchain/langchain.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_models.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_model.dart';

/// Test-only [GenieModel] that calls Gemini directly with a key from the
/// environment. It serialises requests with the same [GeminiRestSerializer]
/// the app uses through the Worker, so what the model sees is what production
/// sends. Never used by the app: the app ships no key.
class DirectGeminiModel implements GenieModel {
  final String apiKey;
  final String modelName;

  /// Gemini 3 thinking level: minimal | low | medium | high.
  final String thinkingLevel;

  int calls = 0;
  int promptTokens = 0;
  int outputTokens = 0;

  DirectGeminiModel({
    required this.apiKey,
    this.modelName = 'gemini-3.5-flash-lite',
    this.thinkingLevel = 'minimal',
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
    final body = <String, dynamic>{
      'contents': GeminiRestSerializer.serializeContents(messages, audio: userAudio),
      'systemInstruction': GeminiRestSerializer.serializeSystemInstruction(messages),
      'generationConfig': {
        if (responseSchema != null && !(forceToolNames != null && forceToolNames.isNotEmpty && tools.isNotEmpty)) ...{
          'responseMimeType': 'application/json',
          'responseSchema': responseSchema,
        },
        'thinkingConfig': {'thinkingLevel': thinkingLevel},
      },
      if (!forceTextOnly && tools.isNotEmpty)
        'tools': GeminiRestSerializer.serializeTools(tools),
      if (!forceTextOnly && tools.isNotEmpty && forceToolNames != null && forceToolNames.isNotEmpty)
        'toolConfig': GeminiRestSerializer.forceToolCall(forceToolNames),
    };

    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent'));
      req.headers
        ..set('x-goog-api-key', apiKey)
        ..contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw HttpException('Gemini ${res.statusCode}: ${text.substring(0, text.length.clamp(0, 400))}');
      }
      final json = jsonDecode(text) as Map<String, dynamic>;
      final usage = GeminiRestSerializer.parseUsage(json);
      calls++;
      promptTokens += usage.promptTokens;
      outputTokens += usage.responseTokens;
      return GenieModelReply(
        GeminiRestSerializer.parseResponse(json),
        AiTokenUsage(
          promptTokens: usage.promptTokens,
          responseTokens: usage.responseTokens,
          totalTokens: usage.totalTokens,
        ),
      );
    } finally {
      client.close();
    }
  }
}
