import 'package:flutter_test/flutter_test.dart';
import 'package:langchain/langchain.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';

void main() {
  test('replays thoughtSignature and groups parallel tool results', () {
    final response = {
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'functionCall': {'name': 'find', 'args': {'q': 'a'}}, 'thoughtSignature': 'sig1'},
              {'functionCall': {'name': 'find', 'args': {'q': 'b'}}},
            ],
          },
        },
      ],
    };
    final ai = GeminiRestSerializer.parseResponse(response);
    expect(ai.toolCalls, hasLength(2));
    expect(ai.toolCalls[0].id, isNot(ai.toolCalls[1].id));

    final contents = GeminiRestSerializer.serializeContents([
      ChatMessage.humanText('hi'),
      ai,
      ChatMessage.tool(toolCallId: ai.toolCalls[0].id, content: 'r1'),
      ChatMessage.tool(toolCallId: ai.toolCalls[1].id, content: 'r2'),
    ]);

    expect(contents, hasLength(3));
    final modelParts = contents[1]['parts'] as List;
    expect((modelParts.first as Map)['thoughtSignature'], 'sig1');
    final toolParts = contents[2]['parts'] as List;
    expect(toolParts, hasLength(2));
    expect(((toolParts.first as Map)['functionResponse'] as Map)['name'], 'find');
  });

  test('thinking config matches model generation', () {
    expect(GeminiRestSerializer.minimalThinkingConfig('gemini-3.5-flash-lite'),
        {'thinkingLevel': 'minimal'});
    expect(GeminiRestSerializer.minimalThinkingConfig('gemini-2.5-flash-lite'),
        {'thinkingBudget': 0});
  });
}
