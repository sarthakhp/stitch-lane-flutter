import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/genie/name_matcher.dart';

int _score(String said, String saved) =>
    NameMatcher.score(NameMatcher.tokens(said), saved);

void main() {
  group('spellings of the same name match', () {
    for (final (said, saved) in const [
      ('mina patel', 'Meena Patel'),
      ('priya', 'Priya Shah'),
      ('shah', 'Priya Shah'),
      ('kavitha rao', 'Kavita Rao'),
      ('sunitha', 'Sunita Joshi'),
      ('geeta', 'Gita Mehta'),
      ('puja', 'Pooja Shah'),
      ('vimla', 'Wimla Devi'),
    ]) {
      test('"$said" ~ "$saved"', () {
        expect(_score(said, saved), greaterThan(0));
      });
    }
  });

  group('different names do not match', () {
    for (final (said, saved) in const [
      ('meena', 'Mira Shah'),
      ('priya', 'Pooja Desai'),
      ('kavita', 'Savita Rao'),
      ('ravi', 'Ramesh Kumar'),
    ]) {
      test('"$said" !~ "$saved"', () => expect(_score(said, saved), 0));
    }
  });

  test('a full name scores higher than a shared first name', () {
    expect(_score('priya shah', 'Priya Shah'), 2);
    expect(_score('priya shah', 'Priya Desai'), 1);
  });

  test('request words are never taken as names', () {
    expect(NameMatcher.tokens('mark blouse ready for meena, 800 each friday'),
        ['meena']);
  });

  test('non-latin text yields no tokens (the model looks those up itself)', () {
    expect(NameMatcher.tokens('પ્રિયા શાહ નો બ્લાઉઝ'), isEmpty);
  });

  test('normalize collapses common variations', () {
    expect(NameMatcher.normalize('Meena'), NameMatcher.normalize('Mina'));
    expect(NameMatcher.normalize('Pooja'), NameMatcher.normalize('Puja'));
    expect(NameMatcher.normalize('Shah'), NameMatcher.normalize('Sah'));
  });
}
