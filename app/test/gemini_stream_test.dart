import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_stream.dart';

Map<String, dynamic> _text(String t, {Map<String, dynamic>? usage}) => {
      'candidates': [
        {'content': {'parts': [{'text': t}]}}
      ],
      if (usage != null) 'usageMetadata': usage,
    };

void main() {
  group('GeminiStreamAssembler', () {
    test('joins text pieces and keeps the last usage', () {
      final a = GeminiStreamAssembler()
        ..add(_text('{"response_', usage: {'promptTokenCount': 5}))
        ..add(_text('text":"Hi"}', usage: {'promptTokenCount': 5, 'candidatesTokenCount': 4}));
      final r = a.response;
      final parts = (r['candidates'] as List).first['content']['parts'] as List;
      expect(parts, hasLength(1));
      expect(parts.first['text'], '{"response_text":"Hi"}');
      expect(r['usageMetadata']['candidatesTokenCount'], 4);
    });

    test('tool calls stay separate, in order, with their signatures', () {
      final a = GeminiStreamAssembler()
        ..add({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'functionCall': {'name': 'find_customers', 'args': {}}, 'thoughtSignature': 'sig'},
                ]
              }
            }
          ]
        })
        ..add({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'functionCall': {'name': 'get_orders', 'args': {}}},
                ]
              },
              'finishReason': 'STOP',
            }
          ]
        });
      final parts = (a.response['candidates'] as List).first['content']['parts'] as List;
      expect(parts.map((p) => (p['functionCall'] as Map)['name']), ['find_customers', 'get_orders']);
      expect(parts.first['thoughtSignature'], 'sig');
    });

    test('a chunk with no candidates is harmless', () {
      final a = GeminiStreamAssembler()..add({'usageMetadata': {'totalTokenCount': 3}});
      expect(a.isEmpty, isTrue);
      expect(a.response['usageMetadata']['totalTokenCount'], 3);
    });
  });

  group('PartialJsonString', () {
    test('shows the answer as it grows', () {
      expect(PartialJsonString.extract('{"response_text":"Pri', 'response_text'), 'Pri');
      expect(PartialJsonString.extract('{"response_text":"Priya owes ₹300.","ui_', 'response_text'),
          'Priya owes ₹300.');
    });

    test('nothing before the field starts', () {
      expect(PartialJsonString.extract('{"response_te', 'response_text'), '');
      expect(PartialJsonString.extract('', 'response_text'), '');
    });

    test('unescapes, and waits for a half-arrived escape', () {
      expect(PartialJsonString.extract(r'{"response_text":"a\nb \"q\" \\', 'response_text'),
          'a\nb "q" \\');
      expect(PartialJsonString.extract(r'{"response_text":"x\u09', 'response_text'), 'x');
      expect(PartialJsonString.extract(r'{"response_text":"કb"}', 'response_text'), 'કb');
    });

    test('Gujarati text passes through', () {
      expect(PartialJsonString.extract('{"response_text":"નમસ્તે', 'response_text'), 'નમસ્તે');
    });
  });
}
