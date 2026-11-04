import 'package:langchain/langchain.dart';

/// Converts LangChain chat messages and tool specs to the Gemini REST API
/// generateContent request shape. Used when routing through the Cloudflare
/// wallet Worker (which calls the Gemini REST API directly) instead of the
/// langchain_google SDK.
/// A voice clip sent to the model alongside her message.
class ChatAudioPart {
  final String base64Data;
  final String mimeType;
  const ChatAudioPart({required this.base64Data, required this.mimeType});
}

class GeminiRestSerializer {
  GeminiRestSerializer._();

  /// Raw model `parts` for each tool-calling turn, keyed by the first tool
  /// call's id. Gemini 3 attaches a `thoughtSignature` to function-call parts
  /// and rejects the next request (400 INVALID_ARGUMENT) if the history is
  /// replayed without it, so those turns are sent back verbatim.
  static final Map<String, List<dynamic>> _rawToolTurns = {};

  /// Puts a stored tool-calling turn back into the replay caches, so a chat
  /// reloaded after an app restart can be sent again with its original
  /// thought signatures. [calls] are the (id, tool name) pairs of that turn.
  static void registerToolTurn(
    List<dynamic> parts,
    List<({String id, String name})> calls,
  ) {
    if (calls.isEmpty) return;
    _rawToolTurns[calls.first.id] = parts;
    for (final c in calls) {
      _toolNames[c.id] = c.name;
    }
  }

  /// The raw model parts of the tool-calling turn whose first call has [id],
  /// for saving with the chat. Null if it is not (or no longer) cached.
  static List<dynamic>? rawTurnFor(String id) => _rawToolTurns[id];

  /// Tool name per call id, for `functionResponse.name`.
  static final Map<String, String> _toolNames = {};
  static int _callSeq = 0;

  /// Rough bound so a long-lived session can't grow these maps forever.
  static const _maxCached = 500;

  /// Converts a list of LangChain [ChatMessage]s to Gemini REST `contents`.
  /// System messages are NOT included here — they go in `systemInstruction`.
  ///
  /// [audio], when given, rides on the first user message as inline audio.
  static List<Map<String, dynamic>> serializeContents(
    List<ChatMessage> messages, {
    ChatAudioPart? audio,
  }) {
    final contents = <Map<String, dynamic>>[];
    var audioPending = audio;
    for (final msg in messages) {
      if (msg is SystemChatMessage) continue; // handled separately
      if (msg is HumanChatMessage) {
        contents.add({
          'role': 'user',
          'parts': [
            {'text': msg.contentAsString},
            if (audioPending != null)
              {
                'inlineData': {
                  'mimeType': audioPending.mimeType,
                  'data': audioPending.base64Data,
                },
              },
          ],
        });
        audioPending = null;
      } else if (msg is AIChatMessage) {
        if (msg.toolCalls.isNotEmpty) {
          final raw = _rawToolTurns[msg.toolCalls.first.id];
          contents.add({
            'role': 'model',
            'parts': raw ??
                msg.toolCalls
                    .map((tc) => {
                          'functionCall': {'name': tc.name, 'args': tc.arguments},
                        })
                    .toList(),
          });
        } else {
          contents.add({
            'role': 'model',
            'parts': [{'text': msg.contentAsString}],
          });
        }
      } else if (msg is ToolChatMessage) {
        final part = {
          'functionResponse': {
            'name': _toolNames[msg.toolCallId] ?? msg.toolCallId,
            'response': {'result': msg.contentAsString},
          },
        };
        // All results for one model turn must go back in a single user turn.
        final last = contents.isEmpty ? null : contents.last;
        final lastParts = last?['parts'] as List?;
        if (last != null &&
            last['role'] == 'user' &&
            lastParts != null &&
            lastParts.every((p) => (p as Map).containsKey('functionResponse'))) {
          lastParts.add(part);
        } else {
          contents.add({'role': 'user', 'parts': [part]});
        }
      }
    }
    return contents;
  }

  /// Extracts the system prompt from the message list (first SystemChatMessage).
  static Map<String, dynamic>? serializeSystemInstruction(List<ChatMessage> messages) {
    for (final msg in messages) {
      if (msg is SystemChatMessage) {
        return {
          'parts': [{'text': msg.contentAsString}],
        };
      }
    }
    return null;
  }

  /// Makes the model answer with a call to one of [names] instead of text.
  static Map<String, dynamic> forceToolCall(Set<String> names) => {
        'functionCallingConfig': {
          'mode': 'ANY',
          'allowedFunctionNames': names.toList()..sort(),
        },
      };

  /// Converts LangChain [ToolSpec]s to Gemini REST `tools` format.
  static List<Map<String, dynamic>> serializeTools(List<ToolSpec> tools) {
    if (tools.isEmpty) return [];
    return [
      {
        'functionDeclarations': tools.map((t) => {
          'name': t.name,
          'description': t.description,
          'parameters': t.inputJsonSchema,
        }).toList(),
      },
    ];
  }

  /// Builds the generationConfig for a JSON-mode response with a schema.
  static Map<String, dynamic> jsonGenerationConfig({
    required Map<String, dynamic> responseSchema,
    String? modelName,
    bool minimalThinking = true,
    String thinkingLevel = 'minimal',
  }) {
    return {
      'responseMimeType': 'application/json',
      'responseSchema': responseSchema,
      if (minimalThinking)
        'thinkingConfig': thinkingConfig(modelName, thinkingLevel),
    };
  }

  /// Thinking setting for [level] (minimal | low | medium | high). Gemini 3
  /// takes the level by name; older models take a token budget.
  static Map<String, dynamic> thinkingConfig(String? modelName, String level) {
    if (level == 'minimal') return minimalThinkingConfig(modelName);
    if ((modelName ?? '').startsWith('gemini-3')) {
      return {'thinkingLevel': level};
    }
    const budgets = {'low': 1024, 'medium': 4096, 'high': 8192};
    return {'thinkingBudget': budgets[level] ?? 0};
  }

  /// Gemini 3 models take `thinkingLevel`; gemini-3.5 rejects the older
  /// `thinkingBudget: 0` with 400 INVALID_ARGUMENT. Same split as
  /// GeminiService._buildGenerationConfig.
  static Map<String, dynamic> minimalThinkingConfig(String? modelName) =>
      (modelName ?? '').startsWith('gemini-3')
          ? {'thinkingLevel': 'minimal'}
          : {'thinkingBudget': 0};

  /// Parses a Gemini REST generateContent response and extracts the
  /// [AIChatMessage], mirroring what langchain_google does internally.
  static AIChatMessage parseResponse(Map<String, dynamic> response) {
    final candidates = response['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      return const AIChatMessage(content: '');
    }
    final content = candidates.first['content'] as Map<String, dynamic>?;
    final parts = content?['parts'] as List<dynamic>? ?? [];

    final toolCalls = <AIChatMessageToolCall>[];
    final textBuffer = StringBuffer();

    for (final part in parts) {
      final p = part as Map<String, dynamic>;
      if (p.containsKey('functionCall')) {
        final fc = p['functionCall'] as Map<String, dynamic>;
        final args = (fc['args'] as Map<String, dynamic>?) ?? {};
        final name = fc['name'] as String;
        final id = '$name#${_callSeq++}';
        _toolNames[id] = name;
        toolCalls.add(AIChatMessageToolCall(
          id: id,
          name: fc['name'] as String,
          argumentsRaw: args.toString(),
          arguments: args,
        ));
      } else if (p.containsKey('text')) {
        textBuffer.write(p['text'] as String);
      }
    }

    if (toolCalls.isNotEmpty) {
      if (_rawToolTurns.length > _maxCached) {
        _rawToolTurns.clear();
        _toolNames.clear();
        for (final tc in toolCalls) {
          _toolNames[tc.id] = tc.name;
        }
      }
      _rawToolTurns[toolCalls.first.id] = parts;
      return AIChatMessage(content: '', toolCalls: toolCalls);
    }
    return AIChatMessage(content: textBuffer.toString());
  }

  /// Extracts token usage from a Gemini REST response's usageMetadata.
  static ({int promptTokens, int responseTokens, int totalTokens, int cachedTokens})
      parseUsage(
    Map<String, dynamic> response,
  ) {
    final meta = response['usageMetadata'] as Map<String, dynamic>?;
    return (
      promptTokens: (meta?['promptTokenCount'] as num?)?.toInt() ?? 0,
      responseTokens: (meta?['candidatesTokenCount'] as num?)?.toInt() ?? 0,
      totalTokens: (meta?['totalTokenCount'] as num?)?.toInt() ?? 0,
      cachedTokens: (meta?['cachedContentTokenCount'] as num?)?.toInt() ?? 0,
    );
  }
}
