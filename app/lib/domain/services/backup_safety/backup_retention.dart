/// Which dated backup copies to keep: one a day for the last [dailyDays] days,
/// then the newest copy of each week for [weeklyWeeks] more weeks. Everything
/// older, and duplicates within a day or week, is pruned. One bad overwrite can
/// then never destroy more than a day's history, and a slow-burning problem
/// noticed weeks later is still recoverable.
class BackupRetention {
  BackupRetention._();

  static const dailyDays = 7;
  static const weeklyWeeks = 4;

  static const filePrefix = 'stitch_genie_backup_';
  static const fileSuffix = '.json';

  /// `stitch_genie_backup_2026-10-28.json` for [day].
  static String fileNameFor(DateTime day) =>
      '$filePrefix${_ymd(day)}$fileSuffix';

  /// The date in a dated copy's name, or null if [name] is not one (the live
  /// backup and the `_prev` copy are not dated copies).
  static DateTime? dateOf(String name) {
    final m = RegExp('^$filePrefix(\\d{4})-(\\d{2})-(\\d{2})\\.json\$')
        .firstMatch(name);
    if (m == null) return null;
    return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  /// From the dated copies' [names], the ones to delete. Names that are not
  /// dated copies are never returned.
  static List<String> toDelete(Iterable<String> names, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final dated = <(String, DateTime)>[
      for (final n in names)
        if (dateOf(n) != null) (n, dateOf(n)!),
    ]..sort((a, b) => b.$2.compareTo(a.$2)); // newest first

    final keep = <String>{};
    final seenDays = <DateTime>{};
    final seenWeeks = <DateTime>{};

    for (final (name, day) in dated) {
      final ageDays = today.difference(day).inDays;
      if (ageDays < 0) {
        keep.add(name); // dated in the future (clock skew): never delete
        continue;
      }
      if (ageDays < dailyDays) {
        if (seenDays.add(day)) keep.add(name);
        continue;
      }
      final week = _weekStart(day);
      final weeksBack = _weekStart(today).difference(week).inDays ~/ 7;
      if (weeksBack <= dailyDays ~/ 7 + weeklyWeeks && seenWeeks.add(week)) {
        keep.add(name); // newest copy of this week (list is newest first)
      }
    }
    return [for (final (name, _) in dated) if (!keep.contains(name)) name];
  }

  static DateTime _weekStart(DateTime d) =>
      DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1));

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
