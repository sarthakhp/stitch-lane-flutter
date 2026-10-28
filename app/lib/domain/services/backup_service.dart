import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../../backend/backend.dart';
import '../../backend/database/backup_data_access.dart';
import '../../constants/app_constants.dart';
import 'audio_backup_recorder.dart';
import 'backup_format.dart';
import 'sync/media_hydration_service.dart';
import 'sync/restore_media_state.dart';

/// Builds backups from, and restores them into, the local database.
///
/// Both directions go through [BackupDataAccess], which uses one transaction:
/// a backup is a consistent snapshot and a restore either fully replaces the
/// data or leaves it exactly as it was. The file layout is versioned by
/// [BackupFormat] so old backups keep restoring.
class BackupService {
  static const String _versionKey = 'version';
  static const String _timestampKey = 'timestamp';
  static const String _appVersionKey = 'appVersion';
  static const String _boxesKey = 'boxes';
  static const String _metadataKey = 'metadata';
  static const String _customersKey = 'customers';
  static const String _ordersKey = 'orders';
  static const String _measurementsKey = 'measurements';
  static const String _settingsKey = 'settings';
  static const String _measurementFieldsKey = 'measurementFields';
  static const String _customerCountKey = 'customerCount';
  static const String _orderCountKey = 'orderCount';
  static const String _measurementCountKey = 'measurementCount';

  /// Kept so readers of older backups (and older apps reading new ones) still
  /// find the field they expect; the real layout version is
  /// [BackupFormat.formatKey].
  static const String _legacyVersion = '1.0.0';

  static Future<String> createBackup() async {
    final data = await BackupDataAccess.readAll();

    final backup = {
      _versionKey: _legacyVersion,
      BackupFormat.formatKey: BackupFormat.current,
      _timestampKey: DateTime.now().toIso8601String(),
      _appVersionKey: await _appVersion(),
      _boxesKey: {
        _customersKey: data.customers.map((c) => c.toJson()).toList(),
        _ordersKey: data.orders.map((o) => o.toJson()).toList(),
        _measurementsKey: data.measurements.map((m) => m.toJson()).toList(),
        _settingsKey: (data.settings ?? AppSettings()).toJson(),
        _measurementFieldsKey:
            data.measurementFields.map((f) => f.toJson()).toList(),
      },
      _metadataKey: {
        _customerCountKey: data.customers.length,
        _orderCountKey: data.orders.length,
        _measurementCountKey: data.measurements.length,
      },
    };

    return jsonEncode(backup);
  }

  static Future<String> _appVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return 'unknown';
    }
  }

  /// Replaces local data with [backupJson]. Everything is decoded and
  /// validated BEFORE the database is touched, and the database change is a
  /// single transaction, so a bad or interrupted restore changes nothing.
  ///
  /// [hydrateMedia] false skips the follow-up download of photos and recordings
  /// from Drive, for sources that already carry them (a zip import).
  static Future<void> restoreBackup(
    String backupJson, {
    DateTime? backupTakenAt,
    bool hydrateMedia = true,
  }) async {
    final decoded = jsonDecode(backupJson);
    if (decoded is! Map<String, dynamic>) {
      throw const BackupFormatException('Invalid backup: not a backup file');
    }
    final upgraded = BackupFormat.upgrade(decoded);

    final data = await _decode(
      upgraded[_boxesKey] as Map<String, dynamic>,
      backupTakenAt: backupTakenAt,
    );
    await BackupDataAccess.replaceAll(data);
    if (hydrateMedia) await afterRestore();
  }

  /// What happens once the data is safely restored: photos and audio download
  /// in the background (see [MediaHydrationService]). Replaceable so tests
  /// don't start network work.
  @visibleForTesting
  static Future<void> Function() afterRestore = _beginMediaHydration;

  static Future<void> _beginMediaHydration() async {
    await RestoreMediaState.markPending();
    unawaited(MediaHydrationService.hydrate());
  }

  /// Decodes the backup into models, rewriting media paths to this device.
  static Future<BackupData> _decode(
    Map<String, dynamic> boxes, {
    DateTime? backupTakenAt,
  }) async {
    final appDir = await getApplicationDocumentsDirectory();
    final localImagesDir = '${appDir.path}/${AppConstants.imagesFolderName}';
    final audioDir = (await AudioBackupRecorder.backupsDirectory()).path;

    final customers = <Customer>[
      for (final json in (boxes[_customersKey] as List? ?? const []))
        Customer.fromJson(json as Map<String, dynamic>),
    ];

    final orders = <Order>[];
    for (final json in (boxes[_ordersKey] as List? ?? const [])) {
      var order = Order.fromJson(json as Map<String, dynamic>);
      if (order.imagePaths.isNotEmpty) {
        order = order.copyWith(
          imagePaths: order.imagePaths
              .map((path) => '$localImagesDir/${path.split('/').last}')
              .toList(),
        );
      }
      if (order.audioFilePaths.isNotEmpty) {
        order = order.copyWith(
          audioFilePaths: order.audioFilePaths
              .map((path) => '$audioDir/${path.split('/').last}')
              .toList(),
        );
      }
      orders.add(order);
    }

    final measurements = <Measurement>[];
    for (final json in (boxes[_measurementsKey] as List? ?? const [])) {
      var measurement = Measurement.fromJson(json as Map<String, dynamic>);
      if (measurement.audioFilePaths.isNotEmpty) {
        measurement = measurement.copyWith(
          audioFilePaths: measurement.audioFilePaths
              .map((p) => '$audioDir/${p.split('/').last}')
              .toList(),
        );
      }
      measurements.add(measurement);
    }

    final rawFields = boxes[_measurementFieldsKey];
    final fields = <MeasurementField>[
      if (rawFields is List)
        for (final item in rawFields)
          if (item is Map)
            MeasurementField.fromJson(Map<String, dynamic>.from(item)),
    ];

    AppSettings? settings;
    final settingsJson = boxes[_settingsKey] as Map<String, dynamic>?;
    if (settingsJson != null) {
      // Auto backup is switched off after a restore on purpose: the restored
      // settings came from another device/time and must not immediately start
      // overwriting the cloud copy. The user is told to turn it back on.
      settings = AppSettings.fromJson(settingsJson).copyWith(
        autoBackupEnabled: false,
        lastBackupTime: backupTakenAt,
        lastBackupStatus: backupTakenAt != null ? 'success' : null,
        lastBackupError: backupTakenAt != null ? '' : null,
      );
    }

    return BackupData(
      customers: customers,
      orders: orders,
      measurements: measurements,
      settings: settings,
      measurementFields: fields,
    );
  }

  static Map<String, dynamic> getBackupMetadata(String backupJson) {
    final backupData = jsonDecode(backupJson) as Map<String, dynamic>;
    final metadata = backupData[_metadataKey] as Map<String, dynamic>?;

    return {
      _versionKey: backupData[_versionKey],
      _timestampKey: backupData[_timestampKey],
      _appVersionKey: backupData[_appVersionKey],
      _customerCountKey: metadata?[_customerCountKey] ?? 0,
      _orderCountKey: metadata?[_orderCountKey] ?? 0,
      _measurementCountKey: metadata?[_measurementCountKey] ?? 0,
    };
  }
}
