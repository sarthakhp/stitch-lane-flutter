import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../constants/app_constants.dart';
import '../../utils/app_logger.dart';
import '../../utils/device_identity.dart';
import 'log_manager_service.dart';

/// Builds a one-file debug report (device + app + session details, then the
/// recent local logs) and opens the share sheet so a tester can send it to
/// the developer over WhatsApp, email, etc. Nothing is uploaded anywhere.
class DebugReportService {
  DebugReportService._();

  static const _logWindowMinutes = 180;

  /// [extra] carries app-state details the caller can see (auth status,
  /// sync role, current screen) without this service depending on them.
  static Future<bool> share({Map<String, String> extra = const {}}) async {
    try {
      final header = await _header(extra);
      final logs = await LogManagerService.getLogsFromLastMinutes(_logWindowMinutes);

      final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final file = File('${(await getTemporaryDirectory()).path}/stitch_genie_debug_$stamp.txt');
      await file.writeAsString(
        '$header\n\n===== LOGS (last $_logWindowMinutes min) =====\n'
        '${logs ?? '(no local logs: file logging was off)'}',
      );

      AppLogger.info('DebugReport: sharing ${file.path}');
      final result = await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path)],
        subject: '${AppConstants.appName} debug report $stamp',
      ));
      return result.status == ShareResultStatus.success;
    } catch (e, st) {
      AppLogger.error('DebugReport: failed to build or share', e, st);
      return false;
    }
  }

  static Future<String> _header(Map<String, String> extra) async {
    final lines = <String, String>{
      'time': DateTime.now().toIso8601String(),
      'deviceId': await DeviceIdentity.getId(),
    };
    try {
      final pkg = await PackageInfo.fromPlatform();
      lines['app'] = '${pkg.version}+${pkg.buildNumber} (${pkg.installerStore ?? 'sideloaded'})';
    } catch (_) {}
    try {
      final a = await DeviceInfoPlugin().androidInfo;
      lines['device'] = '${a.manufacturer} ${a.model}, Android ${a.version.release} (SDK ${a.version.sdkInt})';
    } catch (_) {}
    final user = FirebaseAuth.instance.currentUser;
    lines['firebaseUser'] = user == null ? 'none' : '${user.uid} ${user.email ?? ''}';
    lines.addAll(extra);
    return ['===== ${AppConstants.appName} DEBUG REPORT =====',
      for (final e in lines.entries) '${e.key}: ${e.value}'].join('\n');
  }
}
