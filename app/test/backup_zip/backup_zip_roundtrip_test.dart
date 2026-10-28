import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/backup_zip_reader.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/backup_zip_writer.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/file_digest.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/zip_entry_policy.dart';

const _dataName = ZipEntryPolicy.dataFileName;
const _json = '{"version":"1.0.0","boxes":{"customers":[],"orders":[]}}';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('zip_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File blob(String name, List<int> bytes) =>
      File('${tmp.path}/src_$name')..writeAsBytesSync(bytes);

  Uint8List pattern(int n, int seed) =>
      Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) & 0xff));

  Future<String> writeV2({
    List<(String, Uint8List)> images = const [],
    List<(String, Uint8List)> audios = const [],
    String json = _json,
  }) async {
    final out = '${tmp.path}/v2.zip';
    final w = BackupZipWriter(out)..open();
    w.addData(json);
    for (final (n, b) in images) {
      await w.addImage(blob(n, b), n);
    }
    for (final (n, b) in audios) {
      await w.addAudio(blob(n, b), n);
    }
    await w.finish(counts: {'customers': 0}, appVersion: '1.0.0+test');
    return out;
  }

  /// A zip as the OLD exporter (or anyone) would make it: no manifest.
  String writeRaw(List<ArchiveFile> files, {String name = 'raw.zip'}) {
    final archive = Archive();
    for (final f in files) {
      archive.addFile(f);
    }
    final path = '${tmp.path}/$name';
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    return path;
  }

  ArchiveFile text(String name, String s) => ArchiveFile.bytes(name, utf8.encode(s));

  group('written by the app', () {
    test('everything comes back identical, with checksums that match', () async {
      final img1 = pattern(5000, 1), img2 = pattern(70000, 2), wav = pattern(30000, 3);
      final path = await writeV2(
        images: [('a.jpg', img1), ('b.jpg', img2)],
        audios: [('rec.wav', wav), ('rec.json', Uint8List.fromList(utf8.encode('{"t":"hi"}')))],
      );

      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      expect(zip.dataJson, _json);
      expect(zip.manifest, isNotNull);
      expect([zip.imageCount, zip.audioCount], [2, 2]);
      expect(zip.manifest!.files.length, 5); // data + 4

      final staging = Directory('${tmp.path}/stage');
      final staged = await zip.stage(staging);

      expect(staged.length, 4);
      final byName = {for (final s in staged) s.name: s};
      expect(byName['a.jpg']!.file.readAsBytesSync(), img1);
      expect(byName['b.jpg']!.file.readAsBytesSync(), img2);
      expect(byName['rec.wav']!.file.readAsBytesSync(), wav);
      for (final s in staged) {
        expect(s.digest.sha256, zip.manifest!.fileAt('${s.kind.name == 'image' ? 'images' : 'audios'}/${s.name}')!.sha256);
      }
    });

    test('an empty backup (no photos or recordings) is fine', () async {
      final zip = await BackupZipReader.open(await writeV2());
      addTearDown(zip.close);
      expect(zip.media, isEmpty);
      expect(await zip.stage(Directory('${tmp.path}/s')), isEmpty);
    });

    test('verifyContents accepts a good zip', () async {
      final zip = await BackupZipReader.open(await writeV2(images: [('a.jpg', pattern(1000, 1))]));
      addTearDown(zip.close);
      await zip.verifyContents(Directory('${tmp.path}/scratch'));
      expect(Directory('${tmp.path}/scratch').listSync(), isEmpty, reason: 'scratch is cleaned');
    });

    test('unsafe or duplicate names are refused when writing', () async {
      final w = BackupZipWriter('${tmp.path}/x.zip')..open();
      final f = blob('f', [1]);
      await expectLater(w.addImage(f, '../evil.jpg'), throwsArgumentError);
      await expectLater(w.addImage(f, 'a/b.jpg'), throwsArgumentError);
      await w.addImage(f, 'ok.jpg');
      await expectLater(w.addImage(f, 'ok.jpg'), throwsStateError);
      await w.abort();
      expect(File('${tmp.path}/x.zip').existsSync(), isFalse);
    });

    test('abort leaves no file behind', () async {
      final w = BackupZipWriter('${tmp.path}/partial.zip')..open();
      w.addData(_json);
      await w.abort();
      expect(File('${tmp.path}/partial.zip').existsSync(), isFalse);
    });
  });

  group('written by the first version (no manifest)', () {
    test('imports, and is checked against the zip\'s own CRC32', () async {
      final img = pattern(4000, 9);
      final path = writeRaw([
        text(_dataName, _json),
        ArchiveFile.bytes('images/old.jpg', img),
        ArchiveFile.bytes('audios/old.wav', pattern(2000, 4)),
      ]);
      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      expect(zip.manifest, isNull);
      final staged = await zip.stage(Directory('${tmp.path}/s'));
      expect(staged.firstWhere((s) => s.name == 'old.jpg').file.readAsBytesSync(), img);
    });

    test('a wrapper folder around everything still works', () async {
      final path = writeRaw([
        text('MyBackup/$_dataName', _json),
        ArchiveFile.bytes('MyBackup/images/w.jpg', [1, 2, 3]),
      ]);
      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      expect(zip.imageCount, 1);
      expect(zip.dataJson, _json);
    });
  });

  group('damage is always caught, before anything is used', () {
    test('a flipped byte in a photo (manifest zip)', () async {
      final path = await writeV2(images: [('a.jpg', Uint8List.fromList(List.filled(3000, 0x41)))]);
      _flipByteIn(path, 0x41);
      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      await expectLater(zip.stage(Directory('${tmp.path}/s')),
          throwsA(isA<BackupZipException>()));
    });

    test('a flipped byte in a photo (old zip, CRC32)', () async {
      final path = writeRaw([
        text(_dataName, _json),
        ArchiveFile.noCompress('images/a.jpg', 3000, Uint8List.fromList(List.filled(3000, 0x42))),
      ]);
      _flipByteIn(path, 0x42);
      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      await expectLater(zip.stage(Directory('${tmp.path}/s')),
          throwsA(isA<BackupZipException>()));
    });

    test('a truncated zip', () async {
      final good = await writeV2(images: [('a.jpg', pattern(20000, 1))]);
      final bytes = File(good).readAsBytesSync();
      final cut = File('${tmp.path}/cut.zip')..writeAsBytesSync(bytes.sublist(0, bytes.length - 60));
      await expectLater(BackupZipReader.open(cut.path), throwsA(isA<BackupZipException>()));
    });

    test('not a zip, empty, or missing', () async {
      final text1 = File('${tmp.path}/a.zip')..writeAsStringSync('hello, I am not a zip file at all');
      final empty = File('${tmp.path}/b.zip')..writeAsBytesSync([]);
      for (final p in [text1.path, empty.path, '${tmp.path}/none.zip']) {
        await expectLater(BackupZipReader.open(p), throwsA(isA<BackupZipException>()), reason: p);
      }
    });

    test('data that does not match the manifest checksum', () async {
      final path = writeRaw([
        text(_dataName, _json),
        text('manifest.json', jsonEncode({
          'zipFormat': 2,
          'createdAt': '2026-10-28T10:00:00.000',
          'appVersion': 'x',
          'counts': {},
          'files': [{'path': _dataName, 'size': _json.length, 'sha256': 'a' * 64}],
        })),
      ]);
      await expectLater(BackupZipReader.open(path),
          throwsA(predicate((e) => e.toString().contains('checksum'))));
    });

    test('a file the manifest lists but the zip does not contain', () async {
      final path = writeRaw([
        text(_dataName, _json),
        text('manifest.json', jsonEncode({
          'zipFormat': 2,
          'createdAt': '2026-10-28T10:00:00.000',
          'appVersion': 'x',
          'counts': {},
          'files': [
            {'path': _dataName, 'size': _json.length, 'sha256': FileDigest.sha256OfBytes(utf8.encode(_json))},
            {'path': 'images/lost.jpg', 'size': 10, 'sha256': 'b' * 64},
          ],
        })),
      ]);
      await expectLater(BackupZipReader.open(path),
          throwsA(predicate((e) => e.toString().contains('incomplete'))));
    });

    test('a manifest from a newer app is refused with advice', () async {
      final path = writeRaw([
        text(_dataName, _json),
        text('manifest.json', jsonEncode({'zipFormat': 99, 'createdAt': '2026-01-01', 'files': []})),
      ]);
      await expectLater(BackupZipReader.open(path),
          throwsA(predicate((e) => e.toString().contains('Update the app'))));
    });

    test('no data file, or two of them, or the same photo twice', () async {
      await expectLater(BackupZipReader.open(writeRaw([text('x.txt', 'hi')], name: 'n1.zip')),
          throwsA(isA<BackupZipException>()));
      await expectLater(
          BackupZipReader.open(writeRaw([text('a/$_dataName', _json), text('b/$_dataName', _json)], name: 'n2.zip')),
          throwsA(predicate((e) => e.toString().contains('more than one'))));
      await expectLater(
          BackupZipReader.open(writeRaw([
            text(_dataName, _json),
            ArchiveFile.bytes('images/a.jpg', [1]),
            // the same photo again, spelled with a wrapper folder
            ArchiveFile.bytes('W/images/a.jpg', [2]),
          ], name: 'n3.zip')),
          throwsA(predicate((e) => e.toString().contains('twice'))));
    });
  });

  group('a hostile zip cannot write outside the staging folder', () {
    test('traversal names are ignored, safe ones still imported', () async {
      final path = writeRaw([
        text(_dataName, _json),
        ArchiveFile.bytes('images/good.jpg', [1, 2, 3]),
        ArchiveFile.bytes('images/../../escaped.txt', [9]),
        ArchiveFile.bytes('../escaped2.txt', [9]),
        ArchiveFile.bytes('/tmp/escaped3.txt', [9]),
        ArchiveFile.bytes('images\\..\\escaped4.txt', [9]),
        ArchiveFile.bytes('audios/sub/deep.wav', [9]),
      ]);
      final zip = await BackupZipReader.open(path);
      addTearDown(zip.close);
      expect(zip.media.map((m) => m.name), ['good.jpg']);

      final staging = Directory('${tmp.path}/work/staging');
      await zip.stage(staging);

      final everything = tmp.listSync(recursive: true).whereType<File>().map((f) => f.path.split('/').last);
      expect(everything.where((n) => n.startsWith('escaped')), isEmpty);
      expect(File('${staging.path}/image/good.jpg').existsSync(), isTrue);
      expect(File('/tmp/escaped3.txt').existsSync(), isFalse);
    });
  });
}

/// Changes one byte of stored photo data inside a finished zip file.
void _flipByteIn(String zipPath, int marker) {
  final bytes = File(zipPath).readAsBytesSync();
  final i = bytes.indexOf(marker);
  expect(i, greaterThan(-1), reason: 'test photo data not found in the zip');
  bytes[i + 500] = bytes[i + 500] ^ 0xff;
  File(zipPath).writeAsBytesSync(bytes);
}
