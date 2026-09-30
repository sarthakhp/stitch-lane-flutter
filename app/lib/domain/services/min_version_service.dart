import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../utils/app_logger.dart';

/// Remote "this build is too old, update to continue" switch, for when a
/// shipped build has a bug bad enough (data loss, billing) that it must stop
/// being used. Backed by `app_config/min_version { minBuild: int,
/// message?: string }`; set `minBuild` above the bad build's version code.
///
/// Fails open like [AiKillSwitch]: no doc, a read error, or an unreadable
/// build number all mean "no update required", so an outage here can never
/// lock every user out of the app.
class MinVersionService {
  MinVersionService._();

  static const _collection = 'app_config';
  static const _doc = 'min_version';

  /// Non-null when this build is below `minBuild`: the message to show.
  static final ValueNotifier<String?> updateRequired = ValueNotifier(null);

  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;

  static Future<void> listen() async {
    final int build;
    try {
      build = int.parse((await PackageInfo.fromPlatform()).buildNumber);
    } catch (e) {
      AppLogger.warning('MinVersionService: unknown build number, skipping: $e');
      return;
    }
    await _sub?.cancel();
    _sub = FirebaseFirestore.instance.collection(_collection).doc(_doc).snapshots().listen(
      (snap) {
        final data = snap.data();
        final minBuild = (data?['minBuild'] as num?)?.toInt();
        if (minBuild != null && build < minBuild) {
          AppLogger.warning('MinVersionService: build $build < required $minBuild');
          updateRequired.value = (data?['message'] as String?)?.trim().isNotEmpty == true
              ? data!['message'] as String
              : 'A newer version of the app is required. Please update to continue.';
        } else {
          updateRequired.value = null;
        }
      },
      onError: (e) {
        AppLogger.warning('MinVersionService: listener error, not blocking: $e');
        updateRequired.value = null;
      },
    );
  }
}
