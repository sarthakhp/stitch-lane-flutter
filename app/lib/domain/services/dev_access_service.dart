import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../utils/app_logger.dart';
import '../../utils/device_identity.dart';

/// Gates visibility of the Developer settings section to an explicit list of
/// device IDs kept in Firestore. Purely a UI visibility switch — does not
/// touch [AppSettings] or any business logic, so it can never affect the
/// app's core behavior for regular users.
///
/// Fails closed: if the doc can't be read, or the device isn't on the list,
/// the Developer section stays hidden. Mirrors the pattern used by
/// [AiKillSwitch] (Firestore doc + live listener), but inverted default.
class DevAccessService {
  DevAccessService._();

  static const _collection = 'app_config';
  static const _doc = 'dev_devices';
  static const _field = 'allowedDeviceIds';

  /// Live value for widgets (e.g. the floating debug-report button).
  static final ValueNotifier<bool> allowed = ValueNotifier(false);

  static bool _isAllowed = false;
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
      _subscription;

  static bool get isAllowed => _isAllowed;

  /// Call once after Firebase is ready. Resolves this device's ID, then
  /// starts a live listener against the allowlist doc so a newly-added
  /// device ID is picked up without an app update or restart.
  static Future<void> listen() async {
    final deviceId = await DeviceIdentity.getId();
    _subscription?.cancel();
    _subscription = FirebaseFirestore.instance
        .collection(_collection)
        .doc(_doc)
        .snapshots()
        .listen(
      (snapshot) {
        final ids = snapshot.data()?[_field];
        _setAllowed(ids is List && ids.contains(deviceId));
      },
      onError: (e) {
        AppLogger.warning('DevAccessService: listener error, defaulting to hidden: $e');
        _setAllowed(false);
      },
    );
  }

  static void _setAllowed(bool value) {
    _isAllowed = value;
    allowed.value = value;
    // Tester devices always keep a local log file so a debug report has
    // something in it, even if they never turned on debug logs in settings.
    if (value) AppLogger.enableFileLogging();
  }

  /// Test-only escape hatch.
  static void setAllowedForTesting(bool value) {
    _isAllowed = value;
    allowed.value = value;
  }
}
