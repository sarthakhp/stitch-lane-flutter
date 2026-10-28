import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/domain/services/backup_export_service.dart';
import 'package:stitch_lane_app/domain/services/backup_import_service.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/backup_zip_reader.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/backup_zip_writer.dart';

import 'integration_kit.dart';

/// The zip is her last-resort copy, so this covers it end to end on a real
/// database and real files: export, verify, wipe the "phone", import, compare
/// byte for byte, and every way it can be damaged or abused.
void main() {
  final kit = IntegrationKit('test_zip_export_import.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(kit.freshDatabase);
  tearDown(kit.tearDown);

  Directory sub(String name) => Directory('${kit.docs.path}/$name');
  late Directory images;
  late Directory audio;
  setUp(() {
    images = sub('order_images');
    audio = sub('audio_backups');
  });

  Uint8List bytes(int n, int seed) =>
      Uint8List.fromList(List.generate(n, (i) => (i * 7 + seed) & 0xff));

  File put(Directory dir, String name, List<int> content) {
    dir.createSync(recursive: true);
    return File('${dir.path}/$name')..writeAsBytesSync(content);
  }

  /// A small but complete shop: data, photos, recordings (linked from a
  /// measurement AND from an order), a transcript file, and an old-style
  /// recording stored outside the recordings folder.
  Future<Map<String, Uint8List>> seedShop() async {
    final files = <String, Uint8List>{
      'order_images/photo-1.jpg': bytes(40000, 1),
      'order_images/photo-2.jpg': bytes(90000, 2),
      'audio_backups/dictation-1.wav': bytes(60000, 3),
      'audio_backups/dictation-1.json': Uint8List.fromList(utf8.encode('{"transcript":"mina ka suit"}')),
      'audio_backups/order-note.wav': bytes(20000, 4),
      'legacy-measurement-9.m4a': bytes(15000, 5),
    };
    files.forEach((path, b) => put(File('${kit.docs.path}/$path').parent, path.split('/').last, b));

    await kit.customers.addCustomer(aCustomer('c1', name: 'મીના પટેલ'));
    await kit.customers.addCustomer(aCustomer('c2'));
    await kit.orders.addOrder(anOrder('o1', 'c1').copyWith(
      imagePaths: ['${images.path}/photo-1.jpg', '${images.path}/photo-2.jpg'],
      audioFilePaths: ['${audio.path}/order-note.wav'],
    ));
    await kit.orders.addOrder(anOrder('o2', 'c2'));
    await kit.measurements.addMeasurement(Measurement(
      id: 'm1',
      customerId: 'c1',
      description: 'bust 38',
      created: DateTime(2026, 1, 1),
      modified: DateTime(2026, 1, 1),
      audioFilePaths: [
        '${audio.path}/dictation-1.wav',
        '${kit.docs.path}/legacy-measurement-9.m4a',
      ],
    ));
    return files;
  }

  Future<String> exportShop() async {
    final out = '${kit.scratch.path}/export_${DateTime.now().microsecondsSinceEpoch}.zip';
    final summary = await BackupExportService.buildLocalZip(
      outPath: out,
      orderRepository: kit.orders,
      measurementRepository: kit.measurements,
    );
    await BackupExportService.verifyZip(out, summary, Directory('${out}_scratch'));
    return out;
  }

  /// A new phone: no data, no photos, no recordings.
  Future<void> wipePhone() async {
    await SqliteDatabase.deleteDb();
    for (final e in kit.docs.listSync()) {
      e.deleteSync(recursive: true);
    }
    await SqliteDatabase.database; // a fresh install has an empty database
  }

  group('export then import on a new phone', () {
    test('every record, photo and recording comes back, byte for byte', () async {
      final original = await seedShop();
      final zip = await exportShop();

      await wipePhone();
      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isTrue, reason: result.error);
      expect((await kit.customers.getAllCustomers()).map((c) => c.name),
          containsAll(['મીના પટેલ', 'Customer c2']));
      expect((await kit.orders.getAllOrders()).length, 2);
      expect((await kit.measurements.getAllMeasurements()).length, 1);

      // Photos and recordings, including the order-linked one, the transcript
      // file next to a recording, and the old recording from outside the folder
      // (which now lives with the others).
      expect(File('${images.path}/photo-1.jpg').readAsBytesSync(), original['order_images/photo-1.jpg']);
      expect(File('${images.path}/photo-2.jpg').readAsBytesSync(), original['order_images/photo-2.jpg']);
      expect(File('${audio.path}/dictation-1.wav').readAsBytesSync(), original['audio_backups/dictation-1.wav']);
      expect(File('${audio.path}/dictation-1.json').readAsStringSync(), contains('mina ka suit'));
      expect(File('${audio.path}/order-note.wav').readAsBytesSync(), original['audio_backups/order-note.wav']);
      expect(File('${audio.path}/legacy-measurement-9.m4a').readAsBytesSync(), original['legacy-measurement-9.m4a']);

      // The restored records point at files that exist on this phone.
      final o1 = (await kit.orders.getOrderById('o1'))!;
      expect(o1.imagePaths.every((p) => File(p).existsSync()), isTrue);
      expect(o1.audioFilePaths.every((p) => File(p).existsSync()), isTrue);
      final m1 = (await kit.measurements.getMeasurementById('m1'))!;
      expect(m1.audioFilePaths.every((p) => File(p).existsSync()), isTrue);

      expect(sub('import_staging').existsSync(), isFalse, reason: 'staging is cleaned up');
    });

    test('the export lists everything and checksums it', () async {
      await seedShop();
      final zip = await BackupZipReader.open(await exportShop());
      addTearDown(zip.close);
      expect(zip.manifest!.files.map((f) => f.path), containsAll([
        'stitch_genie_backup.json',
        'images/photo-1.jpg',
        'audios/dictation-1.wav',
        'audios/dictation-1.json',
        'audios/order-note.wav',
        'audios/legacy-measurement-9.m4a',
      ]));
      expect(zip.manifest!.counts['customers'], 2);
      expect(zip.manifest!.counts['images'], 2);
    });

    test('a shop with no photos or recordings exports and imports', () async {
      await kit.customers.addCustomer(aCustomer('c1'));
      await kit.orders.addOrder(anOrder('o1', 'c1'));
      final zip = await exportShop();
      await wipePhone();
      final r = await BackupImportService.importFromZip(zip);
      expect(r.success, isTrue, reason: r.error);
      expect((await kit.orders.getAllOrders()).length, 1);
    });

    test('a zip made by the first version of the app still imports', () async {
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('stitch_genie_backup.json', utf8.encode(jsonEncode({
          'version': '1.0.0',
          'timestamp': '2026-09-01T10:00:00.000',
          'boxes': {
            'customers': [aCustomer('old').toJson()],
            'orders': [anOrder('old-o', 'old').copyWith(imagePaths: ['/other/phone/old.jpg']).toJson()],
            'measurements': [],
          },
        }))))
        ..addFile(ArchiveFile.bytes('images/old.jpg', bytes(3000, 8)))
        ..addFile(ArchiveFile.bytes('audios/old.wav', bytes(2000, 9)));
      final path = '${kit.scratch.path}/legacy_${DateTime.now().microsecondsSinceEpoch}.zip';
      File(path).writeAsBytesSync(ZipEncoder().encode(archive));

      final result = await BackupImportService.importFromZip(path);

      expect(result.success, isTrue, reason: result.error);
      expect(File('${images.path}/old.jpg').readAsBytesSync(), bytes(3000, 8));
      expect(File('${audio.path}/old.wav').existsSync(), isTrue);
      expect((await kit.orders.getOrderById('old-o'))!.imagePaths, ['${images.path}/old.jpg']);
    });
  });

  group('a bad zip changes nothing', () {
    /// What is on the phone, for before/after comparison.
    Future<String> fingerprint() async {
      final names = [
        for (final c in await kit.customers.getAllCustomers()) 'c:${c.id}',
        for (final o in await kit.orders.getAllOrders()) 'o:${o.id}',
        for (final e in kit.docs.listSync(recursive: true).whereType<File>())
          'f:${e.path.substring(kit.docs.path.length)}:${e.lengthSync()}',
      ]..sort();
      return names.join('|');
    }

    test('a photo damaged inside the zip', () async {
      await seedShop();
      final zip = await exportShop();
      // flip a byte of the first photo's stored data
      final data = File(zip).readAsBytesSync();
      final photo = bytes(40000, 1);
      final at = _indexOf(data, photo.sublist(100, 200));
      expect(at, greaterThan(-1));
      data[at + 50] ^= 0xff;
      File(zip).writeAsBytesSync(data);

      final before = await fingerprint();
      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isFalse);
      expect(result.error, anyOf(contains('damaged'), contains('checksum')));
      expect(await fingerprint(), before, reason: 'no row and no file changed');
      expect(sub('import_staging').existsSync(), isFalse);
    });

    test('a truncated zip', () async {
      await seedShop();
      final zip = await exportShop();
      final data = File(zip).readAsBytesSync();
      File(zip).writeAsBytesSync(data.sublist(0, data.length ~/ 2));

      final before = await fingerprint();
      final result = await BackupImportService.importFromZip(zip);

      expect(result.success, isFalse);
      expect(await fingerprint(), before);
    });

    test('hostile entry names write nothing outside the app folders', () async {
      await kit.customers.addCustomer(aCustomer('keep'));
      await kit.orders.addOrder(anOrder('keep-o', 'keep'));
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('stitch_genie_backup.json', utf8.encode(jsonEncode({
          'version': '1.0.0',
          'boxes': {
            'customers': [aCustomer('new').toJson()],
            'orders': [],
            'measurements': [],
          },
        }))))
        ..addFile(ArchiveFile.bytes('images/fine.jpg', [1, 2, 3]))
        ..addFile(ArchiveFile.bytes('images/../../zipslip-1.txt', [9]))
        ..addFile(ArchiveFile.bytes('../zipslip-2.txt', [9]))
        ..addFile(ArchiveFile.bytes('audios/../../../zipslip-3.txt', [9]));
      final path = '${kit.scratch.path}/hostile_${DateTime.now().microsecondsSinceEpoch}.zip';
      File(path).writeAsBytesSync(ZipEncoder().encode(archive));

      final result = await BackupImportService.importFromZip(path);

      expect(result.success, isTrue, reason: result.error);
      // Where a traversal name would land if it were followed from the photo,
      // recording or staging folders.
      final candidates = <Directory>[
        kit.docs,
        kit.scratch,
        kit.scratch.parent,
        images,
        audio,
        sub('import_staging'),
      ];
      final escaped = <String>[
        for (final dir in candidates)
          if (dir.existsSync())
            for (final f in dir.listSync(followLinks: false).whereType<File>())
              if (f.path.split('/').last.startsWith('zipslip')) f.path,
      ];
      expect(escaped, isEmpty);
      expect(File('${images.path}/fine.jpg').existsSync(), isTrue);
    });

    test('if the data swap fails, photos already in place are harmless and data is unchanged',
        () async {
      await kit.customers.addCustomer(aCustomer('keep'));
      await kit.orders.addOrder(anOrder('keep-o', 'keep'));
      put(images, 'clash.jpg', bytes(500, 1)); // a DIFFERENT local file, same name

      // A zip whose data fails only at the very last step of the swap.
      final out = '${kit.scratch.path}/failswap_${DateTime.now().microsecondsSinceEpoch}.zip';
      final w = BackupZipWriter(out)..open();
      w.addData(jsonEncode({
        'version': '1.0.0',
        'formatVersion': 2,
        'boxes': {
          'customers': [aCustomer('new').toJson()],
          'orders': [],
          'measurements': [],
          'measurementFields': [
            {'id': 'dup', 'label': 'A', 'sortOrder': 0},
            {'id': 'dup', 'label': 'B', 'sortOrder': 1},
          ],
        },
      }));
      final newPhoto = put(Directory('${out}_src'), 'new.jpg', bytes(300, 2));
      final clashing = put(Directory('${out}_src'), 'clash.jpg', bytes(700, 3));
      await w.addImage(newPhoto, 'new.jpg');
      await w.addImage(clashing, 'clash.jpg');
      await w.finish(counts: {}, appVersion: 't');

      final result = await BackupImportService.importFromZip(out);

      expect(result.success, isFalse);
      expect((await kit.customers.getAllCustomers()).map((c) => c.id), ['keep']);
      expect((await kit.orders.getAllOrders()).map((o) => o.id), ['keep-o']);
      expect(File('${images.path}/clash.jpg').readAsBytesSync(), bytes(500, 1),
          reason: 'the different local file with the same name is untouched');
      expect(File('${images.path}/clash.jpg.replaced').existsSync(), isFalse);
    });
  });

  group('files that already exist', () {
    Future<String> zipWith(Map<String, Uint8List> images) async {
      final out = '${kit.scratch.path}/files_${DateTime.now().microsecondsSinceEpoch}.zip';
      final w = BackupZipWriter(out)..open();
      w.addData(jsonEncode({
        'version': '1.0.0',
        'formatVersion': 2,
        'boxes': {'customers': [aCustomer('c1').toJson()], 'orders': [], 'measurements': []},
      }));
      for (final e in images.entries) {
        await w.addImage(put(Directory('${out}_src'), e.key, e.value), e.key);
      }
      await w.finish(counts: {}, appVersion: 't');
      return out;
    }

    test('an identical file is left alone', () async {
      put(images, 'same.jpg', bytes(800, 5));
      final result = await BackupImportService.importFromZip(await zipWith({'same.jpg': bytes(800, 5)}));
      expect(result.success, isTrue, reason: result.error);
      expect(result.metadata!['filesAlreadyPresent'], 1);
      expect(File('${images.path}/same.jpg.replaced').existsSync(), isFalse);
    });

    test('a different file with the same name is kept as .replaced, never deleted', () async {
      put(images, 'clash.jpg', bytes(500, 1));
      final result = await BackupImportService.importFromZip(await zipWith({'clash.jpg': bytes(700, 3)}));
      expect(result.success, isTrue, reason: result.error);
      expect(File('${images.path}/clash.jpg').readAsBytesSync(), bytes(700, 3));
      expect(File('${images.path}/clash.jpg.replaced').readAsBytesSync(), bytes(500, 1));
      expect(result.metadata!['oldCopiesKept'], 1);
    });

    test('leftovers from an interrupted import are cleaned up', () async {
      put(sub('import_staging/image'), 'half-written.jpg', bytes(100, 1));
      final result = await BackupImportService.importFromZip(await zipWith({}));
      expect(result.success, isTrue, reason: result.error);
      expect(sub('import_staging').existsSync(), isFalse);
    });
  });

  group('an export is checked before it is trusted', () {
    test('a tampered export fails verification', () async {
      await seedShop();
      final out = '${kit.scratch.path}/tamper_${DateTime.now().microsecondsSinceEpoch}.zip';
      final summary = await BackupExportService.buildLocalZip(
        outPath: out,
        orderRepository: kit.orders,
        measurementRepository: kit.measurements,
      );
      final data = File(out).readAsBytesSync();
      final at = _indexOf(data, bytes(40000, 1).sublist(100, 200));
      data[at + 10] ^= 0xff;
      File(out).writeAsBytesSync(data);

      await expectLater(
        BackupExportService.verifyZip(out, summary, Directory('${out}_scratch')),
        throwsA(isA<BackupZipException>()),
      );
    });
  });
}

int _indexOf(Uint8List haystack, List<int> needle) {
  outer:
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
