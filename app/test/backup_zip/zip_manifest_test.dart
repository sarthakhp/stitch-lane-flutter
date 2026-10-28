import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/file_digest.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/zip_manifest.dart';

final _sha = 'a' * 64;

Map<String, dynamic> _json({List<Map<String, dynamic>>? files, Object? format = 2}) => {
      'zipFormat': format,
      'createdAt': '2026-10-28T10:00:00.000',
      'appVersion': '1.0.0+4',
      'counts': {'customers': 2, 'images': 1},
      'files': files ?? [{'path': 'images/a.jpg', 'size': 10, 'sha256': _sha}],
    };

void main() {
  group('manifest', () {
    test('round-trips', () {
      final m = ZipManifest.fromJson(_json());
      expect(ZipManifest.fromJson(m.toJson()).files.single.path, 'images/a.jpg');
      expect(m.fileAt('images/a.jpg')!.size, 10);
      expect(m.fileAt('images/none.jpg'), isNull);
      expect(m.counts['customers'], 2);
    });

    test('a newer format is refused with a clear message', () {
      expect(() => ZipManifest.fromJson(_json(format: 3)),
          throwsA(predicate((e) => e.toString().contains('newer version'))));
    });

    for (final (name, bad) in [
      ('not an object', ['x']),
      ('no format', {'createdAt': '2026-01-01', 'files': []}),
      ('bad date', {..._json(), 'createdAt': 'yesterday'}),
      ('files not a list', {..._json(), 'files': 'nope'}),
      ('entry not an object', _json(files: [])..['files'] = ['x']),
      ('negative size', _json(files: [{'path': 'a', 'size': -1, 'sha256': _sha}])),
      ('size as text', _json(files: [{'path': 'a', 'size': '10', 'sha256': _sha}])),
      ('short checksum', _json(files: [{'path': 'a', 'size': 1, 'sha256': 'abc'}])),
      ('upper-case checksum', _json(files: [{'path': 'a', 'size': 1, 'sha256': 'A' * 64}])),
      ('duplicate path', _json(files: [
        {'path': 'a', 'size': 1, 'sha256': _sha},
        {'path': 'a', 'size': 1, 'sha256': _sha},
      ])),
    ]) {
      test('rejects: $name', () {
        expect(() => ZipManifest.fromJson(bad), throwsA(isA<ZipFormatException>()));
      });
    }
  });

  group('file digest', () {
    test('matches known values and streams large files', () async {
      final dir = Directory.systemTemp.createTempSync('digest_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final abc = File('${dir.path}/abc')..writeAsStringSync('abc');
      final d = await FileDigest.of(abc);
      expect(d.size, 3);
      expect(d.sha256, 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(d.crc32, 0x352441c2);

      final empty = await FileDigest.of(File('${dir.path}/empty')..writeAsBytesSync([]));
      expect(empty.size, 0);
      expect(empty.sha256, 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');

      final big = File('${dir.path}/big')..writeAsBytesSync(List.filled(5 * 1024 * 1024, 7));
      expect((await FileDigest.of(big)).size, 5 * 1024 * 1024);
    });

    test('bytes and file digests agree', () async {
      final dir = Directory.systemTemp.createTempSync('digest_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/x')..writeAsBytesSync([1, 2, 3, 4, 5]);
      expect((await FileDigest.of(f)).sha256, FileDigest.sha256OfBytes([1, 2, 3, 4, 5]));
    });
  });
}
