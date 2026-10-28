import '../../../constants/app_constants.dart';

enum ZipEntryKind { data, manifest, image, audio, ignored }

/// What an entry inside a backup zip is, decided from its name alone.
class ZipEntryClass {
  final ZipEntryKind kind;

  /// For images and audio: the plain file name the file will be stored under.
  final String? name;

  const ZipEntryClass(this.kind, [this.name]);
  static const ignored = ZipEntryClass(ZipEntryKind.ignored);
}

/// Limits that stop a zip from exhausting the phone (a zip bomb, or a corrupt
/// header claiming absurd sizes). A real shop is far below all of them.
class ZipLimits {
  ZipLimits._();
  static const maxEntries = 200000;
  static const maxEntryBytes = 1024 * 1024 * 1024; // 1 GiB
  static const maxTotalBytes = 8 * 1024 * 1024 * 1024; // 8 GiB
  static const maxDataBytes = 256 * 1024 * 1024; // the JSON itself
}

/// The security boundary of zip import: nothing is ever written to a path taken
/// from the zip. An entry becomes a file only if it is a plain file name
/// directly inside `images/` or `audios/` (optionally under one wrapper folder,
/// as zips made on a desktop have). The name is then used on its own, so no
/// folder, `..`, drive letter or absolute path can ever reach the file system.
class ZipEntryPolicy {
  ZipEntryPolicy._();

  static const dataFileName = AppConstants.backupFileName;
  static const manifestFileName = 'manifest.json';
  static const imagesFolder = 'images';
  static const audiosFolder = 'audios';

  static ZipEntryClass classify(String entryName, {required bool isFile}) {
    if (!isFile) return ZipEntryClass.ignored;

    final normalised = entryName.replaceAll('\\', '/');
    if (normalised.isEmpty ||
        normalised.startsWith('/') ||
        normalised.contains('\u0000')) {
      return ZipEntryClass.ignored;
    }
    final segments = normalised.split('/');
    // Empty ("a//b"), "." and ".." segments mean the name is not a plain path.
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return ZipEntryClass.ignored;
    }
    // Junk that OS tools add.
    if (segments.first == '__MACOSX' || segments.last == '.DS_Store') {
      return ZipEntryClass.ignored;
    }

    final last = segments.last;

    // The data file and manifest may sit at the top or under a wrapper folder.
    if (segments.length <= 2) {
      if (last == dataFileName) return const ZipEntryClass(ZipEntryKind.data);
      if (last == manifestFileName) {
        return const ZipEntryClass(ZipEntryKind.manifest);
      }
    }
    // The old importer accepted the data file at any depth; keep that.
    if (last == dataFileName) return const ZipEntryClass(ZipEntryKind.data);

    // images/<name> or <wrapper>/images/<name>
    if (segments.length >= 2 && segments.length <= 3) {
      final folder = segments[segments.length - 2];
      final kind = switch (folder) {
        imagesFolder => ZipEntryKind.image,
        audiosFolder => ZipEntryKind.audio,
        _ => null,
      };
      if (kind != null && isSafeFileName(last)) {
        return ZipEntryClass(kind, last);
      }
    }
    return ZipEntryClass.ignored;
  }

  /// True for a name that is safe to create as a file directly in a folder.
  static bool isSafeFileName(String name) {
    if (name.isEmpty || name.length > 200) return false;
    if (name == '.' || name == '..' || name.startsWith('.')) return false;
    for (final unit in name.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return false; // control characters
    }
    return !name.contains('/') && !name.contains('\\') && !name.contains(':');
  }
}
