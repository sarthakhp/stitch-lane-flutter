import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';
import 'package:stitch_lane_app/domain/services/ai_runtime_config.dart';

void main() {
  tearDown(AiRuntimeConfig.resetForTesting);

  group('remote config', () {
    test('no document means built-in defaults', () {
      AiRuntimeConfig.apply(null);
      expect(AiRuntimeConfig.chatModel, isNull);
      expect(AiRuntimeConfig.thinkingLevel, 'minimal');
    });

    test('a model and thinking level are picked up and normalised', () {
      AiRuntimeConfig.apply({'chatModel': ' gemini-3.8-flash ', 'thinkingLevel': 'LOW'});
      expect(AiRuntimeConfig.chatModel, 'gemini-3.8-flash');
      expect(AiRuntimeConfig.thinkingLevel, 'low');
    });

    test('junk values fall back instead of breaking the request', () {
      AiRuntimeConfig.apply({'chatModel': '', 'thinkingLevel': 'extreme'});
      expect(AiRuntimeConfig.chatModel, isNull);
      expect(AiRuntimeConfig.thinkingLevel, 'minimal');
    });
  });

  group('thinking settings per model family', () {
    test('gemini 3 takes the level by name', () {
      expect(GeminiRestSerializer.thinkingConfig('gemini-3.5-flash-lite', 'low'),
          {'thinkingLevel': 'low'});
      expect(GeminiRestSerializer.thinkingConfig('gemini-3.8-flash', 'minimal'),
          {'thinkingLevel': 'minimal'});
    });

    test('older models take a token budget, zero for minimal', () {
      expect(GeminiRestSerializer.thinkingConfig('gemini-2.5-flash', 'minimal'),
          {'thinkingBudget': 0});
      expect(GeminiRestSerializer.thinkingConfig('gemini-2.5-flash', 'medium'),
          {'thinkingBudget': 4096});
    });

    test('the generation config carries it', () {
      final cfg = GeminiRestSerializer.jsonGenerationConfig(
        responseSchema: const {'type': 'object'},
        modelName: 'gemini-3.5-flash-lite',
        thinkingLevel: 'high',
      );
      expect(cfg['thinkingConfig'], {'thinkingLevel': 'high'});
      expect(cfg['responseMimeType'], 'application/json');
    });
  });
}
