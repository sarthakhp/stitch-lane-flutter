import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/domain/services/backup_export_service.dart';
import 'package:stitch_lane_app/domain/services/backup_import_service.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/backup_zip_reader.dart';

import 'integration_kit.dart';

/// Zips made by the OLD app must keep importing. This uses a zip produced by the
/// real old exporter (see test/fixtures/legacy_zips/README.md), not one imitated
/// by the test.
void main() {
  final kit = IntegrationKit('test_legacy_zip.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(kit.freshDatabase);
  tearDown(kit.tearDown);

  const fixture = 'test/fixtures/legacy_zips/exporter_sept_release_v1.zip';
  late Directory images;
  late Directory audio;
  setUp(() {
    images = Directory('${kit.docs.path}/order_images');
    audio = Directory('${kit.docs.path}/audio_backups');
  });

  test('the fixture really is an old-format zip (guards the test itself)', () async {
    final zip = await BackupZipReader.open(fixture);
    addTearDown(zip.close);
    expect(zip.manifest, isNull, reason: 'old zips have no manifest');
    expect(jsonDecode(zip.dataJson)['formatVersion'], isNull);
    expect(zip.imageCount, 2);
    expect(zip.audioCount, 1);
  });

  test('validating it tells the user what is inside', () async {
    final v = await BackupImportService.validateZip(fixture);
    expect(v.success, isTrue, reason: v.error);
    expect(v.metadata, containsPair('customerCount', 2));
    expect(v.metadata, containsPair('orderCount', 2));
    expect(v.metadata, containsPair('measurementCount', 1));
    expect(v.metadata, containsPair('imageCount', 2));
    expect(v.metadata, containsPair('audioCount', 1));
  });

  test('importing it restores every record exactly', () async {
    final result = await BackupImportService.importFromZip(fixture);
    expect(result.success, isTrue, reason: result.error);

    final meena = (await kit.customers.getCustomerById('cust-1'))!;
    expect([meena.name, meena.phoneNumber, meena.description], ['મીના પટેલ', '9820011111', 'regular']);
    expect((await kit.customers.getCustomerById('cust-2'))!.name, 'Priya Shah');

    final blouse = (await kit.orders.getOrderById('ord-1'))!;
    expect(blouse.title, 'Blouse');
    expect(blouse.description, '- **Fabric:** silk');
    expect(blouse.status, OrderStatus.ready);
    expect([blouse.value, blouse.totalPaidAmount, blouse.outstanding], [800, 300, 500]);
    expect(blouse.payments.single.amount, 300);
    expect(blouse.dueDate, DateTime(2026, 7, 1));

    final plain = (await kit.orders.getOrderById('ord-2'))!;
    expect(plain.value, isNull, reason: '"price not decided" stays undecided');

    final m = (await kit.measurements.getMeasurementById('meas-1'))!;
    expect(m.description, contains('Bust'));
  });

  test('its photos and recording come back and the records point at them', () async {
    final result = await BackupImportService.importFromZip(fixture);
    expect(result.success, isTrue, reason: result.error);

    expect(File('${images.path}/11111111-aaaa.jpg').existsSync(), isTrue);
    expect(File('${images.path}/22222222-bbbb.jpg').existsSync(), isTrue);
    expect(File('${audio.path}/dictation-2026-06-30.wav').existsSync(), isTrue);

    final blouse = (await kit.orders.getOrderById('ord-1'))!;
    expect(blouse.imagePaths, [
      '${images.path}/11111111-aaaa.jpg',
      '${images.path}/22222222-bbbb.jpg',
    ]);
    expect(blouse.imagePaths.every((p) => File(p).existsSync()), isTrue);
    final m = (await kit.measurements.getMeasurementById('meas-1'))!;
    expect(m.audioFilePaths.every((p) => File(p).existsSync()), isTrue);
  });

  test('the old exporter never included an order-linked recording; import still works',
      () async {
    final result = await BackupImportService.importFromZip(fixture);
    expect(result.success, isTrue, reason: result.error);
    // The order refers to a recording that was never in the zip. That is a gap
    // in the OLD zip, not an import failure, and nothing crashes on it.
    final blouse = (await kit.orders.getOrderById('ord-1'))!;
    expect(blouse.audioFilePaths.single.endsWith('order-only.wav'), isTrue);
    expect(File(blouse.audioFilePaths.single).existsSync(), isFalse);
  });

  test('importing it twice in a row is harmless', () async {
    expect((await BackupImportService.importFromZip(fixture)).success, isTrue);
    final second = await BackupImportService.importFromZip(fixture);
    expect(second.success, isTrue, reason: second.error);
    expect(second.metadata!['filesAlreadyPresent'], 3);
    expect((await kit.customers.getAllCustomers()).length, 2);
    expect(Directory(images.path).listSync().where((f) => f.path.endsWith('.replaced')), isEmpty);
  });

  test('old zip -> new app -> new-format zip -> another phone: nothing is lost on the way',
      () async {
    expect((await BackupImportService.importFromZip(fixture)).success, isTrue);

    // Export it again with the current exporter.
    final out = '${kit.scratch.path}/chain_${DateTime.now().microsecondsSinceEpoch}.zip';
    final summary = await BackupExportService.buildLocalZip(
      outPath: out,
      orderRepository: kit.orders,
      measurementRepository: kit.measurements,
    );
    await BackupExportService.verifyZip(out, summary, Directory('${out}_scratch'));
    expect(summary.images, 2);
    expect(summary.audios, 1);

    // A new phone.
    await SqliteDatabase.deleteDb();
    for (final e in kit.docs.listSync()) {
      e.deleteSync(recursive: true);
    }
    await SqliteDatabase.database;

    final result = await BackupImportService.importFromZip(out);
    expect(result.success, isTrue, reason: result.error);
    expect((await kit.customers.getCustomerById('cust-1'))!.name, 'મીના પટેલ');
    final blouse = (await kit.orders.getOrderById('ord-1'))!;
    expect([blouse.value, blouse.totalPaidAmount, blouse.outstanding], [800, 300, 500]);
    expect(blouse.imagePaths.every((p) => File(p).existsSync()), isTrue);
    expect(File('${audio.path}/dictation-2026-06-30.wav').existsSync(), isTrue);
  });
}
