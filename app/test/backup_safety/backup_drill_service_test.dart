import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stitch_lane_app/domain/services/backup_format.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/backup_drill_service.dart';
import 'package:stitch_lane_app/domain/services/drive_auth_service.dart';

String _good() => jsonEncode({
      'version': '1.0.0',
      'formatVersion': BackupFormat.current,
      'boxes': {
        'customers': [{'id': 'c1', 'name': 'A'}],
        'orders': [{'id': 'o1', 'customerId': 'c1'}],
        'measurements': [],
      },
    });

void main() {
  final at = DateTime(2026, 10, 28, 9);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a good backup is recorded and read back', () async {
    final r = await BackupDrillService.run(
      localCustomers: 1,
      localOrders: 1,
      now: at,
      download: () async => (json: _good(), modifiedTime: at),
    );
    expect(r!.ok, isTrue);
    final saved = await BackupDrillService.last();
    expect(saved!.ok, isTrue);
    expect(saved.at, at);
    expect(saved.summary, contains('1 customers'));
  });

  test('a damaged backup is recorded as bad', () async {
    final r = await BackupDrillService.run(
      localCustomers: 1,
      localOrders: 1,
      now: at,
      download: () async => (json: '{broken', modifiedTime: at),
    );
    expect(r!.ok, isFalse);
    expect((await BackupDrillService.last())!.ok, isFalse);
  });

  test('no backup on Drive is a failed drill, not a crash', () async {
    final r = await BackupDrillService.run(
        localCustomers: 1, localOrders: 1, now: at, download: () async => null);
    expect(r!.ok, isFalse);
    expect(r.summary, contains('No backup'));
  });

  test('Drive unreachable says nothing about the backup: nothing is recorded', () async {
    final signedOut = await BackupDrillService.run(
      localCustomers: 1,
      localOrders: 1,
      download: () async => throw const DriveAuthException(DriveAuthReason.needsReauth),
    );
    final offline = await BackupDrillService.run(
      localCustomers: 1,
      localOrders: 1,
      download: () async => throw Exception('SocketException'),
    );
    expect(signedOut, isNull);
    expect(offline, isNull);
    expect(await BackupDrillService.last(), isNull);
  });

  test('a drill is due after a week, or never run', () {
    expect(BackupDrillService.isDue(null, at), isTrue);
    final recent = StoredDrill(at: at.subtract(const Duration(days: 3)), ok: true, summary: '');
    final old = StoredDrill(at: at.subtract(const Duration(days: 8)), ok: true, summary: '');
    expect(BackupDrillService.isDue(recent, at), isFalse);
    expect(BackupDrillService.isDue(old, at), isTrue);
  });

  test('a corrupt stored result is ignored', () async {
    SharedPreferences.setMockInitialValues({'backup_drill_last': 'not json'});
    expect(await BackupDrillService.last(), isNull);
  });
}
