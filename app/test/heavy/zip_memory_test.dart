@Tags(['heavy'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_export_service.dart';
import 'package:stitch_lane_app/domain/services/backup_import_service.dart';

import '../integration/integration_kit.dart';

/// The reason the zip code streams: a real shop's backup is hundreds of MB of
/// photos and recordings. This builds one (~300 MB), exports, verifies, wipes and
/// imports it, sampling the process's memory the whole time, and fails if
/// memory grows anywhere near the size of the backup. (The first version needed
/// about three times the backup size.)
///
/// Slow and disk-hungry (about 1 GB of temporary files), so it only runs with
/// `flutter test --tags heavy` and in CI, not in `scripts/check.sh`.
void main() {
  final kit = IntegrationKit('test_zip_memory.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(kit.freshDatabase);
  tearDown(kit.tearDown);

  const photoCount = 150;
  const photoBytes = 2 * 1024 * 1024;
  const budgetBytes = 150 * 1024 * 1024; // vs. ~900 MB for the old approach

  test('a ~300 MB backup never needs the whole zip in memory', () async {
    final images = Directory('${kit.docs.path}/order_images')..createSync(recursive: true);
    final block = Uint8List(photoBytes);
    for (var i = 0; i < photoCount; i++) {
      for (var j = 0; j < photoBytes; j++) {
        block[j] = (j * 131 + i * 17 + (j >> 8)) & 0xff;
      }
      File('${images.path}/photo-$i.jpg').writeAsBytesSync(block);
    }
    await kit.customers.addCustomer(aCustomer('c1'));
    await kit.orders.addOrder(anOrder('o1', 'c1'));

    final baseline = ProcessInfo.currentRss;
    var peak = baseline;
    final sampler = Timer.periodic(const Duration(milliseconds: 25), (_) {
      final now = ProcessInfo.currentRss;
      if (now > peak) peak = now;
    });
    addTearDown(sampler.cancel);

    final out = '${kit.scratch.path}/big_${DateTime.now().microsecondsSinceEpoch}.zip';
    final summary = await BackupExportService.buildLocalZip(
      outPath: out,
      orderRepository: kit.orders,
      measurementRepository: kit.measurements,
    );
    await BackupExportService.verifyZip(out, summary, Directory('${out}_scratch'));
    final zipMb = File(out).lengthSync() / (1024 * 1024);

    for (final e in kit.docs.listSync()) {
      e.deleteSync(recursive: true);
    }
    final result = await BackupImportService.importFromZip(out);
    sampler.cancel();

    expect(result.success, isTrue, reason: result.error);
    expect(Directory('${kit.docs.path}/order_images').listSync().length, photoCount);
    final grew = peak - baseline;
    // ignore: avoid_print
    print('zip ${zipMb.toStringAsFixed(0)} MB; memory grew by '
        '${(grew / (1024 * 1024)).toStringAsFixed(0)} MB at peak');
    expect(grew, lessThan(budgetBytes),
        reason: 'memory must stay far below the ${zipMb.toStringAsFixed(0)} MB backup size');
    File(out).deleteSync();
  }, timeout: const Timeout(Duration(minutes: 10)));
}
