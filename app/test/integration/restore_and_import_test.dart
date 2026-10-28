import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/constants/app_constants.dart';
import 'package:stitch_lane_app/domain/services/backup_import_service.dart';
import 'package:stitch_lane_app/domain/services/backup_service.dart';

import 'integration_kit.dart';

/// The ways data gets back onto a phone, run against a real database: the
/// zip import and the restore, including every way they can go wrong. The
/// rule under test is the same each time: it fully works, or nothing changes.
void main() {
  final kit = IntegrationKit('test_restore_import.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(kit.freshDatabase);
  tearDown(kit.tearDown);

  Future<void> seedShop(String tag, {int customers = 2}) async {
    for (var i = 0; i < customers; i++) {
      await kit.customers.addCustomer(aCustomer('$tag-c$i', name: '$tag customer $i'));
      await kit.orders.addOrder(anOrder('$tag-o$i', '$tag-c$i'));
    }
    await kit.measurements.addMeasurement(Measurement(
      id: '$tag-m',
      customerId: '$tag-c0',
      description: 'bust 38',
      created: DateTime(2026, 1, 1),
      modified: DateTime(2026, 1, 1),
    ));
  }

  Future<List<String>> customerIds() async =>
      (await kit.customers.getAllCustomers()).map((c) => c.id).toList()..sort();

  String zipPath(Archive archive) {
    final bytes = ZipEncoder().encode(archive);
    final file = File('${kit.scratch.createTempSync('zip_').path}/backup.zip')
      ..writeAsBytesSync(bytes);
    return file.path;
  }

  ArchiveFile text(String name, String content) =>
      ArchiveFile(name, utf8.encode(content).length, utf8.encode(content));

  group('zip import', () {
    test('replaces the data, writes the photos, and saves a safety copy first',
        () async {
      await seedShop('incoming');
      final backupJson = await BackupService.createBackup();
      await SqliteDatabase.deleteDb();
      await seedShop('current'); // what is on the phone now

      final zip = zipPath(Archive()
        ..addFile(text(AppConstants.backupFileName, backupJson))
        ..addFile(ArchiveFile('images/pic.jpg', 3, [1, 2, 3]))
        ..addFile(ArchiveFile('audios/rec.m4a', 2, [9, 9])));

      final progress = <String>[];
      final result = await BackupImportService.importFromZip(zip, onProgress: progress.add);

      expect(result.success, isTrue, reason: result.error);
      expect(await customerIds(), ['incoming-c0', 'incoming-c1']);
      expect((await kit.orders.getAllOrders()).map((o) => o.id).toSet(),
          {'incoming-o0', 'incoming-o1'});
      expect(File('${kit.docs.path}/${AppConstants.imagesFolderName}/pic.jpg').existsSync(), isTrue);
      expect(progress.join(' '), contains('safety copy'));
      expect(await DbSnapshotService.listSnapshots(), isNotEmpty,
          reason: 'the old data must be recoverable');
      expect((await kit.settings.getSettings()).autoBackupEnabled, isFalse);
    });

    test('a zip without a backup file changes nothing', () async {
      await seedShop('keep');
      final zip = zipPath(Archive()..addFile(text('readme.txt', 'hi')));

      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isFalse);
      expect(await customerIds(), ['keep-c0', 'keep-c1']);
    });

    test('a damaged backup file changes nothing', () async {
      await seedShop('keep');
      final zip = zipPath(Archive()..addFile(text(AppConstants.backupFileName, '{"version": "1.0.0", "boxes": [oops')));

      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isFalse);
      expect(await customerIds(), ['keep-c0', 'keep-c1']);
    });

    test('a record that cannot be read stops the import before the data is touched',
        () async {
      await seedShop('keep');
      final broken = jsonEncode({
        'version': '1.0.0',
        'boxes': {
          'customers': [{'id': 'x', 'name': 'X', 'created': '2026-01-01T00:00:00.000'}],
          'orders': [{'id': 'bad-order'}], // no customerId, no dates
          'measurements': [],
        },
      });
      final zip = zipPath(Archive()..addFile(text(AppConstants.backupFileName, broken)));

      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isFalse);
      expect(await customerIds(), ['keep-c0', 'keep-c1']);
      expect((await kit.orders.getAllOrders()).length, 2);
    });

    test('an incompatible backup version is refused up front', () async {
      await seedShop('keep');
      final zip = zipPath(Archive()
        ..addFile(text(AppConstants.backupFileName,
            jsonEncode({'version': '9.9.9', 'boxes': {}}))));

      final validation = await BackupImportService.validateZip(zip);

      expect(validation.success, isFalse);
      expect(validation.error, contains('version'));
    });

    test('a file that is not a zip is refused', () async {
      final f = File('${kit.scratch.createTempSync('nz_').path}/x.zip')
        ..writeAsStringSync('this is not a zip');
      expect((await BackupImportService.validateZip(f.path)).success, isFalse);
      expect((await BackupImportService.validateZip('/no/such/file.zip')).success, isFalse);
    });
  });

  group('restore', () {
    test('what was backed up is exactly what comes back, in any language', () async {
      await kit.customers.addCustomer(aCustomer('c1', name: 'મીના પટેલ', phone: '9820011111'));
      await kit.customers.addCustomer(aCustomer('c2', name: 'प्रिया शाह'));
      await kit.orders.addOrder(anOrder('o1', 'c1', payments: [
        PaymentEntry(id: 'p1', date: DateTime(2026, 10, 5), amount: 300),
      ]));
      await kit.orders.addOrder(anOrder('o2', 'c2', value: null)); // undecided price
      final backup = await BackupService.createBackup();

      await SqliteDatabase.deleteDb();
      await BackupService.restoreBackup(backup);

      expect((await kit.customers.getCustomerById('c1'))!.name, 'મીના પટેલ');
      expect((await kit.customers.getCustomerById('c2'))!.name, 'प्रिया शाह');
      final o1 = (await kit.orders.getOrderById('o1'))!;
      expect([o1.value, o1.totalPaidAmount, o1.outstanding], [1000, 300, 700]);
      expect((await kit.orders.getOrderById('o2'))!.value, isNull);
    });

    test('a record that fails to read half-way leaves the data exactly as it was',
        () async {
      await seedShop('keep');
      final backup = jsonDecode(await BackupService.createBackup()) as Map<String, dynamic>;
      // Poison the LAST order so the problem is found late.
      ((backup['boxes'] as Map)['orders'] as List).add({'id': 'late-bad'});

      await expectLater(BackupService.restoreBackup(jsonEncode(backup)), throwsA(anything));

      expect(await customerIds(), ['keep-c0', 'keep-c1']);
      expect((await kit.orders.getAllOrders()).length, 2);
    });

    test('a failure inside the database step rolls everything back', () async {
      await seedShop('keep');
      final backup = jsonDecode(await BackupService.createBackup()) as Map<String, dynamic>;
      // Two measurement fields with one id: valid to read, but the LAST insert
      // fails, after customers, orders and measurements were already replaced.
      (backup['boxes'] as Map)['measurementFields'] = [
        {'id': 'dup', 'label': 'A', 'sortOrder': 0},
        {'id': 'dup', 'label': 'B', 'sortOrder': 1},
      ];

      await expectLater(BackupService.restoreBackup(jsonEncode(backup)), throwsA(anything));

      expect(await customerIds(), ['keep-c0', 'keep-c1']);
      expect((await kit.orders.getAllOrders()).length, 2);
      expect((await kit.measurements.getAllMeasurements()).length, 1);
    });

    test('restoring over an existing shop replaces it completely', () async {
      await seedShop('old', customers: 3);
      final target = jsonEncode({
        'version': '1.0.0',
        'formatVersion': 2,
        'boxes': {
          'customers': [aCustomer('n1').toJson()],
          'orders': [anOrder('n-o', 'n1').toJson()],
          'measurements': [],
        },
      });

      await BackupService.restoreBackup(target);

      expect(await customerIds(), ['n1']);
      expect((await kit.orders.getAllOrders()).map((o) => o.id), ['n-o']);
      expect(await kit.measurements.getAllMeasurements(), isEmpty);
    });
  });
}
