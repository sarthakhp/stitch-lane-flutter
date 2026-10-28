/// The backup file's schema version and the chain that upgrades old files.
///
/// Why this exists: restore used to require `version == '1.0.0'` exactly, so
/// the first time the file layout changed, every backup already sitting in
/// users' Drive would have become unrestorable. Now each layout change adds
/// one upgrade step here, and old backups keep restoring forever.
///
/// To change the file layout: bump [current], add a `_vNToVN+1` step to
/// [_upgrades], and add a test with a real old-format sample.
class BackupFormat {
  BackupFormat._();

  /// Layout version written into every new backup.
  static const int current = 2;

  static const String formatKey = 'formatVersion';
  static const String _legacyVersionKey = 'version';

  /// One step per format version: key N upgrades a version-N file to N+1.
  static final Map<int, Map<String, dynamic> Function(Map<String, dynamic>)>
      _upgrades = {
    1: _v1ToV2,
  };

  /// Returns [data] upgraded to [current], or throws [BackupFormatException]
  /// if it can't be restored safely. Never mutates [data].
  static Map<String, dynamic> upgrade(Map<String, dynamic> data) {
    var version = detectVersion(data);
    if (version > current) {
      throw BackupFormatException(
        'This backup was made by a newer version of the app (format $version). '
        'Update the app and try again.',
      );
    }
    if (data['boxes'] is! Map) {
      throw const BackupFormatException('Invalid backup: missing data');
    }

    var result = Map<String, dynamic>.from(data);
    while (version < current) {
      final step = _upgrades[version];
      if (step == null) {
        throw BackupFormatException('No way to upgrade backup format $version');
      }
      result = step(result);
      version++;
    }
    return result;
  }

  /// Files from before versioning have no [formatKey]; they are format 1 when
  /// their legacy `version` string is a 1.x release.
  static int detectVersion(Map<String, dynamic> data) {
    final declared = data[formatKey];
    if (declared is int) return declared;

    final legacy = data[_legacyVersionKey];
    if (legacy is String && legacy.startsWith('1.')) return 1;
    throw BackupFormatException(
      'Unrecognised backup version: ${legacy ?? 'missing'}',
    );
  }

  // v1 -> v2: the data layout is identical; v2 only adds the explicit format
  // stamp and the real app version in the header.
  static Map<String, dynamic> _v1ToV2(Map<String, dynamic> data) =>
      {...data, formatKey: 2};
}

class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);

  @override
  String toString() => message;
}
