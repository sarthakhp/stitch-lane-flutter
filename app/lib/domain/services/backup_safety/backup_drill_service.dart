import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../backend/backend.dart';
import '../../../utils/app_logger.dart';
import '../drive_auth_service.dart';
import '../drive_service.dart';
import 'backup_drill.dart';

/// The outcome of the last drill, kept on the phone.
class StoredDrill {
  final DateTime at;
  final bool ok;
  final String summary;

  const StoredDrill({required this.at, required this.ok, required this.summary});

  Map<String, dynamic> toJson() =>
      {'at': at.toIso8601String(), 'ok': ok, 'summary': summary};

  static StoredDrill? fromJson(Object? json) {
    if (json is! Map) return null;
    final at = DateTime.tryParse('${json['at']}');
    if (at == null) return null;
    return StoredDrill(
      at: at,
      ok: json['ok'] == true,
      summary: '${json['summary'] ?? ''}',
    );
  }
}

typedef DrillDownload = Future<({String json, DateTime? modifiedTime})?> Function();

/// Downloads the latest Drive backup and reads it like a restore would (see
/// [BackupDrill]) without changing anything. Runs from the Backup screen on
/// demand and about once a week in the background, so a backup that cannot be
/// restored is found while the phone still has the data.
class BackupDrillService {
  BackupDrillService._();

  static const _key = 'backup_drill_last';
  static const interval = Duration(days: 7);

  static Future<StoredDrill?> last() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      return raw == null ? null : StoredDrill.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static bool isDue(StoredDrill? last, DateTime now) =>
      last == null || now.difference(last.at) >= interval;

  /// Runs one drill. Returns null when Drive could not be reached at all (no
  /// network, signed out): that says nothing about the backup, so it is not
  /// recorded and not reported.
  static Future<StoredDrill?> run({
    required int localCustomers,
    required int localOrders,
    DrillDownload? download,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final BackupDrillResult result;
    try {
      final fetched = await (download ?? DriveService.downloadBackupWithTime)();
      result = fetched == null
          ? const BackupDrillResult(
              ok: false,
              customers: 0,
              orders: 0,
              measurements: 0,
              summary: 'No backup was found on Google Drive.',
            )
          : BackupDrill.check(
              fetched.json,
              localCustomers: localCustomers,
              localOrders: localOrders,
            );
    } on DriveAuthException {
      return null;
    } catch (e) {
      AppLogger.warning('BackupDrill: could not reach Drive: $e');
      return null;
    }

    final stored = StoredDrill(at: at, ok: result.ok, summary: result.summary);
    try {
      await (await SharedPreferences.getInstance())
          .setString(_key, jsonEncode(stored.toJson()));
    } catch (_) {}
    if (!result.ok) {
      // Reaches Crashlytics: an unreadable backup is the worst thing to find
      // out about during a real emergency.
      AppLogger.error('BACKUP_DRILL_FAILED: ${result.summary}');
    } else {
      AppLogger.info('BackupDrill: ${result.summary}');
    }
    return stored;
  }

  /// Weekly background drill. Quiet when nothing is due or Drive is not set up.
  static Future<void> runIfDue() async {
    try {
      if (!isDue(await last(), DateTime.now())) return;
      if (!await DriveService.isSignedIn()) return;
      final customers = await RepositoryFactory.createCustomerRepository().getAllCustomers();
      final orders = await RepositoryFactory.createOrderRepository().getAllOrders();
      await run(localCustomers: customers.length, localOrders: orders.length);
    } catch (e) {
      AppLogger.warning('BackupDrill: skipped: $e');
    }
  }
}
