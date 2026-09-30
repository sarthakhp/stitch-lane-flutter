import 'package:device_info_plus/device_info_plus.dart';

/// Stable-ish per-install device identifier, used only to gate visibility of
/// internal developer tooling (see [DevAccessService]) — not a security
/// boundary and not used anywhere in business logic.
///
/// Resolved once and cached; changes only if the app is uninstalled or the
/// device is factory reset.
class DeviceIdentity {
  DeviceIdentity._();

  static String? _cachedId;

  /// Android ID on Android, identifierForVendor on iOS. Returns 'unknown' if
  /// the platform plugin fails for any reason — callers should treat that as
  /// "never matches an allowlist entry" rather than erroring.
  static Future<String> getId() async {
    if (_cachedId != null) return _cachedId!;
    final plugin = DeviceInfoPlugin();
    try {
      final androidInfo = await plugin.androidInfo;
      _cachedId = androidInfo.id;
    } catch (_) {
      try {
        final iosInfo = await plugin.iosInfo;
        _cachedId = iosInfo.identifierForVendor ?? 'unknown';
      } catch (_) {
        _cachedId = 'unknown';
      }
    }
    return _cachedId!;
  }
}
