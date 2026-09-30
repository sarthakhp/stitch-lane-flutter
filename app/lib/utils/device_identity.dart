import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// Per-install identifier, used only to gate internal tester tooling (see
/// [DevAccessService]) and label debug reports. Not a security boundary and
/// not used in business logic.
///
/// A random UUID generated on first use and kept in shared preferences. It
/// was previously `androidInfo.id`, which is the Android *build* ID (e.g.
/// "UKQ1.231108.001") and is shared by every phone on the same firmware, so
/// it could not tell devices apart. Survives restarts and sign-outs; resets
/// on uninstall or clearing app data.
class DeviceIdentity {
  DeviceIdentity._();

  static const _prefsKey = 'tester_device_id';
  static String? _cachedId;

  /// Returns 'unknown' if storage fails; callers treat that as "never
  /// matches an allowlist entry".
  static Future<String> getId() async {
    if (_cachedId != null) return _cachedId!;
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString(_prefsKey);
      if (id == null) {
        id = const Uuid().v4();
        await prefs.setString(_prefsKey, id);
      }
      _cachedId = id;
    } catch (_) {
      _cachedId = 'unknown';
    }
    return _cachedId!;
  }
}
