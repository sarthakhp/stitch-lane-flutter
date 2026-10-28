import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/backup_retention.dart';

void main() {
  final now = DateTime(2026, 10, 28, 15); // a Wednesday
  String name(DateTime d) => BackupRetention.fileNameFor(d);
  List<String> everyDayFrom(DateTime start) => [
        for (var d = start; !d.isAfter(DateTime(2026, 10, 28)); d = d.add(const Duration(days: 1)))
          name(d),
      ];

  test('file names round-trip', () {
    final n = name(DateTime(2026, 3, 9));
    expect(n, 'stitch_genie_backup_2026-03-09.json');
    expect(BackupRetention.dateOf(n), DateTime(2026, 3, 9));
  });

  test('the live file, the previous copy and strangers are not dated copies', () {
    for (final n in ['stitch_genie_backup.json', 'stitch_genie_backup_prev.json', 'notes.txt', 'stitch_genie_backup_2026-13.json']) {
      expect(BackupRetention.dateOf(n), isNull, reason: n);
    }
  });

  test('the last seven days are all kept', () {
    final files = everyDayFrom(DateTime(2026, 10, 22)); // 22..28 = 7 days
    expect(BackupRetention.toDelete(files, now), isEmpty);
  });

  test('older copies thin out to the newest of each week', () {
    final files = everyDayFrom(DateTime(2026, 8, 1));
    final del = BackupRetention.toDelete(files, now).toSet();
    final kept = files.where((f) => !del.contains(f)).toList();

    // 7 daily + at most 5 weekly (the week of the 7-day window plus 4 more)
    expect(kept.length, lessThanOrEqualTo(7 + 5));
    expect(kept.length, greaterThanOrEqualTo(7 + 4));
    // everything in the last 7 days survives
    for (var d = 22; d <= 28; d++) {
      expect(kept, contains(name(DateTime(2026, 10, d))));
    }
    // nothing older than ~5 weeks beyond the window survives
    expect(kept, isNot(contains(name(DateTime(2026, 8, 1)))));
  });

  test('within a week the NEWEST copy is the one kept', () {
    // Mon 12 Oct .. Sun 18 Oct are all older than 7 days (today is Wed 28 Oct).
    final week = [for (var d = 12; d <= 18; d++) name(DateTime(2026, 10, d))];
    final del = BackupRetention.toDelete(week, now).toSet();
    final kept = week.where((f) => !del.contains(f)).toList();
    expect(kept, [name(DateTime(2026, 10, 18))]);
  });

  test('applying the rule twice changes nothing more', () {
    final files = everyDayFrom(DateTime(2026, 8, 1));
    final del = BackupRetention.toDelete(files, now).toSet();
    final kept = files.where((f) => !del.contains(f)).toList();
    expect(BackupRetention.toDelete(kept, now), isEmpty);
  });

  test('non-dated names are never returned for deletion', () {
    final del = BackupRetention.toDelete(
        ['stitch_genie_backup.json', 'stitch_genie_backup_prev.json', name(DateTime(2020, 1, 1))], now);
    expect(del, [name(DateTime(2020, 1, 1))]);
  });

  test('a copy dated in the future (clock skew) is never deleted', () {
    final future = name(DateTime(2027, 1, 1));
    expect(BackupRetention.toDelete([future], now), isEmpty);
  });
}
