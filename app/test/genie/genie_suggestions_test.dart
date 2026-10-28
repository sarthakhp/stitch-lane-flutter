import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_data.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_suggestions.dart';

void main() {
  test('a busy shop gets specific, numbered suggestions first', () {
    final s = GenieSuggestions.from(const GenieShopSnapshot(
        dueToday: 3, overdue: 2, readyToCollect: 4, unpaidTotal: 5400));
    expect(s, hasLength(4));
    expect(s[0], 'Show my 2 overdue orders');
    expect(s[1], 'What is due today? (3)');
    expect(s[2], contains('(4)'));
    expect(s[3], contains('₹5400'));
  });

  test('singular overdue reads naturally', () {
    expect(GenieSuggestions.from(const GenieShopSnapshot(overdue: 1)).first,
        'Show my 1 overdue order');
  });

  test('a quiet shop still gets useful generic suggestions', () {
    final s = GenieSuggestions.from(GenieShopSnapshot.empty);
    expect(s, ['How much did I earn this month?', 'Show orders due this week']);
  });
}
