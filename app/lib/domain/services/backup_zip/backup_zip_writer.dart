import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import 'file_digest.dart';
import 'zip_entry_policy.dart';
import 'zip_manifest.dart';

class ZipWriteSummary {
  final int images;
  final int audios;
  final int totalBytes;
  final ZipManifest manifest;

  const ZipWriteSummary({
    required this.images,
    required this.audios,
    required this.totalBytes,
    required this.manifest,
  });
}

/// Builds a backup zip on disk, one file at a time. Nothing but the file being
/// written is ever in memory, however large the backup, and `manifest.json`
/// (names, sizes, SHA-256 of everything) is written last.
///
/// Photos are stored as they are (already compressed JPEGs); the data and
/// recordings are deflated.
class BackupZipWriter {
  BackupZipWriter(this.path);

  final String path;
  final ZipFileEncoder _encoder = ZipFileEncoder();
  final List<ManifestFile> _files = [];
  final Set<String> _names = {};
  int _images = 0;
  int _audios = 0;
  int _bytes = 0;
  bool _opened = false;
  bool _done = false;

  void open() {
    final file = File(path);
    file.parent.createSync(recursive: true);
    if (file.existsSync()) file.deleteSync();
    _encoder.create(path);
    _opened = true;
  }

  /// The data file (`stitch_genie_backup.json`).
  void addData(String json) {
    final bytes = Uint8List.fromList(utf8.encode(json));
    _register(ZipEntryPolicy.dataFileName, bytes.length,
        FileDigest.sha256OfBytes(bytes));
    _encoder.addArchiveFile(ArchiveFile.bytes(ZipEntryPolicy.dataFileName, bytes));
  }

  Future<void> addImage(File file, String name) =>
      _addFile(ZipEntryKind.image, file, name);

  Future<void> addAudio(File file, String name) =>
      _addFile(ZipEntryKind.audio, file, name);

  /// For content that is already in memory (a file just downloaded from Drive).
  void addBytes(ZipEntryKind kind, String name, Uint8List bytes) {
    final entry = _entryName(kind, name);
    _register(entry, bytes.length, FileDigest.sha256OfBytes(bytes));
    _encoder.addArchiveFile(kind == ZipEntryKind.image
        ? ArchiveFile.noCompress(entry, bytes.length, bytes)
        : ArchiveFile.bytes(entry, bytes));
    _count(kind);
  }

  Future<void> _addFile(ZipEntryKind kind, File file, String name) async {
    final entry = _entryName(kind, name);
    // Hash first (one streaming read), then let the encoder stream it in.
    final digest = await FileDigest.of(file);
    _register(entry, digest.size, digest.sha256);

    final input = InputFileStream(file.path);
    try {
      final af = ArchiveFile.stream(entry, input);
      if (kind == ZipEntryKind.image) af.compression = CompressionType.none;
      _encoder.addArchiveFile(af);
    } finally {
      await input.close();
    }
    _count(kind);
  }

  String _entryName(ZipEntryKind kind, String name) {
    assert(_opened, 'call open() first');
    if (!ZipEntryPolicy.isSafeFileName(name)) {
      throw ArgumentError('Not a safe file name for a backup zip: $name');
    }
    final folder = kind == ZipEntryKind.image
        ? ZipEntryPolicy.imagesFolder
        : ZipEntryPolicy.audiosFolder;
    return '$folder/$name';
  }

  void _register(String entry, int size, String sha256) {
    if (!_names.add(entry)) {
      throw StateError('Duplicate zip entry: $entry');
    }
    _files.add(ManifestFile(path: entry, size: size, sha256: sha256));
    _bytes += size;
  }

  void _count(ZipEntryKind kind) {
    if (kind == ZipEntryKind.image) {
      _images++;
    } else {
      _audios++;
    }
  }

  /// Writes the manifest last and closes the zip.
  Future<ZipWriteSummary> finish({
    required Map<String, int> counts,
    required String appVersion,
    DateTime? now,
  }) async {
    final manifest = ZipManifest(
      createdAt: now ?? DateTime.now(),
      appVersion: appVersion,
      counts: {...counts, 'images': _images, 'audios': _audios},
      files: List.unmodifiable(_files),
    );
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson())));
    _encoder.addArchiveFile(ArchiveFile.bytes(ZipEntryPolicy.manifestFileName, bytes));
    await _encoder.close();
    _done = true;
    return ZipWriteSummary(
      images: _images,
      audios: _audios,
      totalBytes: _bytes,
      manifest: manifest,
    );
  }

  /// Closes and deletes a zip that is not going to be used.
  Future<void> abort() async {
    if (_opened && !_done) {
      try {
        await _encoder.close();
      } catch (_) {}
    }
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}
