import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_zip/zip_entry_policy.dart';

ZipEntryClass c(String name, {bool file = true}) =>
    ZipEntryPolicy.classify(name, isFile: file);

void main() {
  group('names that become files', () {
    test('plain images and audio', () {
      expect(c('images/abc.jpg').kind, ZipEntryKind.image);
      expect(c('images/abc.jpg').name, 'abc.jpg');
      expect(c('audios/2026-10-28T10-00.wav').kind, ZipEntryKind.audio);
      expect(c('audios/rec.json').name, 'rec.json'); // transcript sidecars
    });

    test('one wrapper folder, as zips made on a desktop have', () {
      expect(c('MyBackup/images/a.jpg').kind, ZipEntryKind.image);
      expect(c('MyBackup/audios/a.wav').name, 'a.wav');
    });

    test('Gujarati and spaces in a file name are fine', () {
      expect(c('images/મીના 1.jpg').name, 'મીના 1.jpg');
    });
  });

  group('zip slip: nothing outside the two folders can ever be written', () {
    for (final evil in [
      'images/../../evil.txt',
      'images/../evil.jpg',
      '../images/evil.jpg',
      'images/..',
      'images/./a.jpg',
      '/etc/passwd',
      '/images/a.jpg',
      'images//a.jpg',
      'images\\..\\..\\evil.jpg',
      '..\\evil.jpg',
      'C:\\Windows\\a.jpg',
      'images/C:evil.jpg',
      'images/a.jpg\u0000.png',
      'images/sub/folder/a.jpg',
      'a/b/images/a.jpg',
      'audios/../../databases/stitch.db',
      'images/.hidden.jpg',
    ]) {
      test('ignored: ${evil.replaceAll('\u0000', '\\0')}', () {
        final r = c(evil);
        expect(r.kind, ZipEntryKind.ignored);
        expect(r.name, isNull);
      });
    }

    test('a safe name never contains a separator, so it cannot leave its folder', () {
      for (final name in ['images/a.jpg', 'x/audios/b.wav']) {
        final r = c(name);
        expect(r.name!.contains('/'), isFalse);
        expect(r.name!.contains('\\'), isFalse);
        expect(r.name!.contains('..'), isFalse);
      }
    });
  });

  group('everything else', () {
    test('the data file, top level or under a wrapper', () {
      expect(c('stitch_genie_backup.json').kind, ZipEntryKind.data);
      expect(c('Backup/stitch_genie_backup.json').kind, ZipEntryKind.data);
    });

    test('the manifest, top level or under a wrapper', () {
      expect(c('manifest.json').kind, ZipEntryKind.manifest);
      expect(c('Backup/manifest.json').kind, ZipEntryKind.manifest);
      expect(c('deep/er/manifest.json').kind, ZipEntryKind.ignored);
    });

    test('folders, junk and strangers are ignored', () {
      expect(c('images/', file: false).kind, ZipEntryKind.ignored);
      expect(c('__MACOSX/images/._a.jpg').kind, ZipEntryKind.ignored);
      expect(c('images/.DS_Store').kind, ZipEntryKind.ignored);
      expect(c('readme.txt').kind, ZipEntryKind.ignored);
      expect(c('').kind, ZipEntryKind.ignored);
    });

    test('over-long and control-character names are not safe', () {
      expect(ZipEntryPolicy.isSafeFileName('a' * 201), isFalse);
      expect(ZipEntryPolicy.isSafeFileName('a\nb.jpg'), isFalse);
      expect(ZipEntryPolicy.isSafeFileName(''), isFalse);
      expect(ZipEntryPolicy.isSafeFileName('ok.jpg'), isTrue);
    });
  });
}
