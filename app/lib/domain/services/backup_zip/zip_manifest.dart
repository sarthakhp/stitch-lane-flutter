import 'zip_entry_policy.dart';

class ZipFormatException implements Exception {
  final String message;
  const ZipFormatException(this.message);
  @override
  String toString() => message;
}

/// One file listed in the manifest.
class ManifestFile {
  final String path; // inside the zip, e.g. images/abc.jpg
  final int size;
  final String sha256; // lower-case hex

  const ManifestFile({required this.path, required this.size, required this.sha256});

  Map<String, dynamic> toJson() => {'path': path, 'size': size, 'sha256': sha256};
}

/// `manifest.json`: what the zip is supposed to contain, so a damaged,
/// truncated or tampered zip is caught before anything on the phone changes.
class ZipManifest {
  static const currentFormat = 2;

  final int zipFormat;
  final DateTime createdAt;
  final String appVersion;
  final Map<String, int> counts;
  final List<ManifestFile> files;

  const ZipManifest({
    this.zipFormat = currentFormat,
    required this.createdAt,
    required this.appVersion,
    required this.counts,
    required this.files,
  });

  Map<String, dynamic> toJson() => {
        'zipFormat': zipFormat,
        'createdAt': createdAt.toIso8601String(),
        'appVersion': appVersion,
        'counts': counts,
        'files': [for (final f in files) f.toJson()],
      };

  /// Strict: anything unexpected is an error, never silently accepted.
  static ZipManifest fromJson(Object? json) {
    if (json is! Map) throw const ZipFormatException('The manifest is not an object.');
    final format = json['zipFormat'];
    if (format is! int) throw const ZipFormatException('The manifest has no format number.');
    if (format > currentFormat) {
      throw const ZipFormatException(
          'This backup was made by a newer version of the app. Update the app to open it.');
    }
    final created = DateTime.tryParse('${json['createdAt']}');
    if (created == null) throw const ZipFormatException('The manifest has no valid date.');

    final rawFiles = json['files'];
    if (rawFiles is! List) throw const ZipFormatException('The manifest has no file list.');
    final seen = <String>{};
    final files = <ManifestFile>[];
    for (final f in rawFiles) {
      if (f is! Map) throw const ZipFormatException('A manifest entry is broken.');
      final path = f['path'];
      final size = f['size'];
      final sha = f['sha256'];
      if (path is! String || size is! int || size < 0 || sha is! String) {
        throw const ZipFormatException('A manifest entry is incomplete.');
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
        throw ZipFormatException('A checksum in the manifest is not valid: $path');
      }
      if (!seen.add(path)) {
        throw ZipFormatException('The manifest lists $path twice.');
      }
      files.add(ManifestFile(path: path, size: size, sha256: sha));
    }
    if (files.length > ZipLimits.maxEntries) {
      throw const ZipFormatException('The manifest lists too many files.');
    }

    final rawCounts = json['counts'];
    final counts = <String, int>{
      if (rawCounts is Map)
        for (final e in rawCounts.entries)
          if (e.value is int) '${e.key}': e.value as int,
    };
    return ZipManifest(
      zipFormat: format,
      createdAt: created,
      appVersion: '${json['appVersion'] ?? 'unknown'}',
      counts: counts,
      files: files,
    );
  }

  ManifestFile? fileAt(String path) {
    for (final f in files) {
      if (f.path == path) return f;
    }
    return null;
  }
}
