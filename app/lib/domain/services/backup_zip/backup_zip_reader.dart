import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import 'file_digest.dart';
import 'zip_entry_policy.dart';
import 'zip_manifest.dart';

/// A problem with a backup zip, worded for the user.
class BackupZipException implements Exception {
  final String message;
  const BackupZipException(this.message);
  @override
  String toString() => message;
}

class ZipMediaEntry {
  final ZipEntryKind kind;
  final String name;
  final ArchiveFile file;

  const ZipMediaEntry(this.kind, this.name, this.file);

  int get size => file.size;
  String get path =>
      '${kind == ZipEntryKind.image ? ZipEntryPolicy.imagesFolder : ZipEntryPolicy.audiosFolder}/$name';
}

/// A media file extracted to the staging folder and checked.
class StagedFile {
  final ZipEntryKind kind;
  final String name;
  final File file;
  final FileDigest digest;

  const StagedFile({
    required this.kind,
    required this.name,
    required this.file,
    required this.digest,
  });
}

/// A backup zip that has been opened and had its structure checked: names,
/// limits, the data file and the manifest. Reading the media happens in
/// [stage] / [verifyContents], one file at a time.
class OpenedBackupZip {
  OpenedBackupZip._({
    required this.path,
    required this.dataJson,
    required this.manifest,
    required this.media,
    required InputFileStream input,
  }) : _input = input;

  final String path;
  final String dataJson;

  /// Null for zips made before format 2 (verified by the CRC32 in the zip).
  final ZipManifest? manifest;
  final List<ZipMediaEntry> media;
  final InputFileStream _input;

  int get imageCount => media.where((m) => m.kind == ZipEntryKind.image).length;
  int get audioCount => media.where((m) => m.kind == ZipEntryKind.audio).length;

  /// Extracts every media file into [staging] and checks it. Returns only
  /// verified files; throws on the first problem. Nothing outside [staging] is
  /// touched.
  Future<List<StagedFile>> stage(
    Directory staging, {
    void Function(String status)? onProgress,
  }) async {
    final out = <StagedFile>[];
    for (var i = 0; i < media.length; i++) {
      final entry = media[i];
      onProgress?.call('Checking file ${i + 1} of ${media.length}...');
      final folder = Directory('${staging.path}/${entry.kind.name}');
      await folder.create(recursive: true);
      final dest = File('${folder.path}/${entry.name}');
      await _extract(entry, dest);
      final digest = await _verify(entry, dest);
      out.add(StagedFile(kind: entry.kind, name: entry.name, file: dest, digest: digest));
    }
    return out;
  }

  /// Reads and checks every media file without keeping any (used to verify a
  /// freshly written export). [scratch] is a folder the check may use.
  Future<void> verifyContents(Directory scratch) async {
    await scratch.create(recursive: true);
    for (final entry in media) {
      final tmp = File('${scratch.path}/verify.tmp');
      await _extract(entry, tmp);
      try {
        await _verify(entry, tmp);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    }
  }

  Future<void> _extract(ZipMediaEntry entry, File dest) async {
    if (await dest.exists()) await dest.delete();
    final output = OutputFileStream(dest.path);
    try {
      entry.file.writeContent(output);
    } catch (e) {
      await output.close();
      throw BackupZipException(
          'Could not read "${entry.name}" from the zip. It may be damaged.');
    }
    await output.close();
  }

  Future<FileDigest> _verify(ZipMediaEntry entry, File extracted) async {
    final digest = await FileDigest.of(extracted);
    final listed = manifest?.fileAt(entry.path);
    if (listed != null) {
      if (digest.size != listed.size || digest.sha256 != listed.sha256) {
        throw BackupZipException(
            '"${entry.name}" does not match the backup\'s checksum. The zip is damaged.');
      }
    } else {
      // Format 1: the zip's own header carries the size and CRC32.
      final crc = entry.file.crc32;
      if (digest.size != entry.size || (crc != null && digest.crc32 != crc)) {
        throw BackupZipException(
            '"${entry.name}" is damaged inside the zip (its checksum does not match).');
      }
    }
    return digest;
  }

  Future<void> close() async {
    try {
      await _input.close();
    } catch (_) {}
  }
}

class BackupZipReader {
  BackupZipReader._();

  /// Opens [zipPath] and checks everything that can be checked without reading
  /// the photos and recordings. Throws [BackupZipException] with a plain-words
  /// message when the zip must not be used.
  static Future<OpenedBackupZip> open(String zipPath) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      throw const BackupZipException('The backup file could not be found.');
    }
    if (await file.length() == 0) {
      throw const BackupZipException('The backup file is empty.');
    }

    final input = InputFileStream(zipPath);
    try {
      final Archive archive;
      try {
        archive = ZipDecoder().decodeStream(input);
      } catch (_) {
        throw const BackupZipException(
            'This is not a readable zip. It may be damaged or incomplete.');
      }
      final opened = _inspect(zipPath, archive, input);
      return opened;
    } catch (_) {
      await input.close();
      rethrow;
    }
  }

  static OpenedBackupZip _inspect(String zipPath, Archive archive, InputFileStream input) {
    if (archive.length > ZipLimits.maxEntries) {
      throw const BackupZipException('The zip has far too many files to be a backup.');
    }

    final dataEntries = <ArchiveFile>[];
    final manifestEntries = <ArchiveFile>[];
    final media = <ZipMediaEntry>[];
    final seen = <String>{};
    var total = 0;

    for (final entry in archive) {
      if (entry.isFile) {
        if (entry.size > ZipLimits.maxEntryBytes) {
          throw BackupZipException('"${entry.name}" is far too large to be part of a backup.');
        }
        total += entry.size;
        if (total > ZipLimits.maxTotalBytes) {
          throw const BackupZipException('The zip is too large to be a backup.');
        }
      }
      if (entry.isSymbolicLink) continue;
      final cls = ZipEntryPolicy.classify(entry.name, isFile: entry.isFile);
      switch (cls.kind) {
        case ZipEntryKind.data:
          dataEntries.add(entry);
        case ZipEntryKind.manifest:
          manifestEntries.add(entry);
        case ZipEntryKind.image:
        case ZipEntryKind.audio:
          final item = ZipMediaEntry(cls.kind, cls.name!, entry);
          if (!seen.add(item.path)) {
            throw BackupZipException(
                'The zip contains "${cls.name}" twice, so it cannot be trusted.');
          }
          media.add(item);
        case ZipEntryKind.ignored:
          break;
      }
    }

    final data = _single(dataEntries, 'the backup data');
    if (data == null) {
      throw const BackupZipException(
          'This zip has no backup data (stitch_genie_backup.json). It is not a Stitch Genie backup.');
    }
    if (data.size > ZipLimits.maxDataBytes) {
      throw const BackupZipException('The backup data is too large to be real.');
    }
    final dataBytes = data.readBytes();
    if (dataBytes == null || dataBytes.isEmpty) {
      throw const BackupZipException('The backup data in the zip is empty.');
    }
    final String dataJson;
    try {
      dataJson = utf8.decode(dataBytes);
    } catch (_) {
      throw const BackupZipException('The backup data is damaged (not valid text).');
    }

    ZipManifest? manifest;
    final manifestEntry = _single(manifestEntries, 'the manifest');
    if (manifestEntry != null) {
      try {
        final bytes = manifestEntry.readBytes() ?? Uint8List(0);
        manifest = ZipManifest.fromJson(jsonDecode(utf8.decode(bytes)));
      } on ZipFormatException catch (e) {
        throw BackupZipException(e.message);
      } catch (_) {
        throw const BackupZipException('The zip\'s manifest is damaged.');
      }
      _checkAgainstManifest(manifest, dataBytes, media);
    }

    return OpenedBackupZip._(
      path: zipPath,
      dataJson: dataJson,
      manifest: manifest,
      media: List.unmodifiable(media),
      input: input,
    );
  }

  /// The one entry of a kind; the shallowest if several, and an error if two
  /// are equally plausible (it is then impossible to know which is real).
  static ArchiveFile? _single(List<ArchiveFile> entries, String what) {
    if (entries.isEmpty) return null;
    int depth(ArchiveFile f) => f.name.split(RegExp(r'[\\/]')).length;
    entries.sort((a, b) => depth(a).compareTo(depth(b)));
    if (entries.length > 1 && depth(entries[0]) == depth(entries[1])) {
      throw BackupZipException('The zip has more than one copy of $what.');
    }
    return entries.first;
  }

  static void _checkAgainstManifest(
    ZipManifest manifest,
    List<int> dataBytes,
    List<ZipMediaEntry> media,
  ) {
    final listedData = manifest.fileAt(ZipEntryPolicy.dataFileName);
    if (listedData != null &&
        (listedData.size != dataBytes.length ||
            listedData.sha256 != FileDigest.sha256OfBytes(dataBytes))) {
      throw const BackupZipException(
          'The backup data does not match its checksum. The zip is damaged.');
    }
    final present = {for (final m in media) m.path: m};
    for (final listed in manifest.files) {
      if (listed.path == ZipEntryPolicy.dataFileName) continue;
      final found = present[listed.path];
      if (found == null) {
        throw BackupZipException(
            'The zip is incomplete: "${listed.path.split('/').last}" is missing.');
      }
      if (found.size != listed.size) {
        throw BackupZipException(
            '"${found.name}" has the wrong size in the zip. It is damaged.');
      }
    }
  }
}
