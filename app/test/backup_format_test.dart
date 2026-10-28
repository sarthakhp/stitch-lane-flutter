import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_format.dart';

void main() {
  // A real v1 file as written by every released app so far.
  Map<String, dynamic> v1() => {
        'version': '1.0.0',
        'timestamp': '2026-01-01T00:00:00.000',
        'appVersion': '1.0.0',
        'boxes': {
          'customers': [
            {'id': 'c1'},
          ],
          'orders': [],
          'measurements': [],
        },
        'metadata': {'customerCount': 1, 'orderCount': 0, 'measurementCount': 0},
      };

  test('a legacy v1 backup upgrades to the current format, data untouched', () {
    final input = v1();
    final out = BackupFormat.upgrade(input);

    expect(out[BackupFormat.formatKey], BackupFormat.current);
    expect((out['boxes'] as Map)['customers'], [
      {'id': 'c1'},
    ]);
    expect(input.containsKey(BackupFormat.formatKey), isFalse,
        reason: 'upgrade must not mutate its input');
  });

  test('a current-format backup passes through unchanged', () {
    final current = {...v1(), BackupFormat.formatKey: BackupFormat.current};
    expect(BackupFormat.upgrade(current)[BackupFormat.formatKey], BackupFormat.current);
  });

  test('a backup from a NEWER app is refused with a clear message', () {
    final future = {...v1(), BackupFormat.formatKey: BackupFormat.current + 1};
    expect(
      () => BackupFormat.upgrade(future),
      throwsA(isA<BackupFormatException>().having(
          (e) => e.message, 'message', contains('newer version of the app'))),
    );
  });

  test('missing or unknown version and missing data are rejected', () {
    expect(() => BackupFormat.upgrade({'boxes': {}}),
        throwsA(isA<BackupFormatException>()));
    expect(() => BackupFormat.upgrade({'version': '9.9.9', 'boxes': {}}),
        throwsA(isA<BackupFormatException>()));
    expect(() => BackupFormat.upgrade({'version': '1.0.0'}),
        throwsA(isA<BackupFormatException>()));
  });
}
