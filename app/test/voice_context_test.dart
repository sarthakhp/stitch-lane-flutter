import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/models/customer.dart';
import 'package:stitch_lane_app/domain/services/voice_context.dart';

Customer _c(String name) =>
    Customer(id: name, name: name, created: DateTime(2026));

void main() {
  test('lists customer names once each and tells the model not to invent', () {
    final text = VoiceContext.describe([_c('Meena Patel'), _c('Priya Shah'), _c('meena patel')]);
    expect('Meena Patel'.allMatches(text).length, 1);
    expect(text, contains('Priya Shah'));
    expect(text, contains('never add words she did not say'));
  });

  test('a long customer list is cut at the limit', () {
    final text = VoiceContext.describe(
        [for (var i = 0; i < 1000; i++) _c('Customer$i')]);
    expect(text, contains('Customer${VoiceContext.maxNames - 1},'.replaceAll(',', '')));
    expect(text, isNot(contains('Customer${VoiceContext.maxNames},')));
  });

  test('with no customers it still carries the tailoring words', () {
    final text = VoiceContext.describe(const []);
    expect(text, isNot(contains('Customer names')));
    expect(text, contains('blouse'));
  });
}
