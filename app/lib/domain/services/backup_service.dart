import 'dart:async';
import 'dart:convert';
import 'package:path_provider/path_provider.dart';
import '../../backend/backend.dart';
import '../../constants/app_constants.dart';
import 'audio_backup_recorder.dart';
import 'sync/media_hydration_service.dart';
import 'sync/restore_media_state.dart';

class BackupService {
  static const String _backupVersion = '1.0.0';
  static const String _appVersion = '1.0.0';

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

  static Future<String> createBackup({
    required CustomerRepository customerRepository,
    required OrderRepository orderRepository,
    required MeasurementRepository measurementRepository,
    required SettingsRepository settingsRepository,
    MeasurementFieldRepository? measurementFieldRepository,
  }) async {
    final customers = await customerRepository.getAllCustomers();
    final orders = await orderRepository.getAllOrders();
    final measurements = await measurementRepository.getAllMeasurements();
    final settings = await settingsRepository.getSettings();
    final measurementFields =
        await measurementFieldRepository?.getAll() ?? const [];

    final backup = {
      _versionKey: _backupVersion,
      _timestampKey: DateTime.now().toIso8601String(),
      _appVersionKey: _appVersion,
      _boxesKey: {
        _customersKey: customers.map((c) => c.toJson()).toList(),
        _ordersKey: orders.map((o) => o.toJson()).toList(),
        _measurementsKey: measurements.map((m) => m.toJson()).toList(),
        _settingsKey: settings.toJson(),
        _measurementFieldsKey:
            measurementFields.map((f) => f.toJson()).toList(),
      },
      _metadataKey: {
        _customerCountKey: customers.length,
        _orderCountKey: orders.length,
        _measurementCountKey: measurements.length,
      },
    };

    return jsonEncode(backup);
  }

  /// Restores the database from [backupJson] and returns as soon as the data is
  /// in place, so the user can start using the app immediately. Photos and audio
  /// are NOT downloaded here — they are pulled lazily on view and swept in the
  /// background by [MediaHydrationService] (kicked here and re-kicked on every
  /// launch until complete). This keeps a fresh login fast and makes the media
  /// download resumable across app kills. Nothing is ever deleted.
  static Future<void> restoreBackup(
    String backupJson, {
    required CustomerRepository customerRepository,
    required OrderRepository orderRepository,
    required MeasurementRepository measurementRepository,
    required SettingsRepository settingsRepository,
    MeasurementFieldRepository? measurementFieldRepository,
    DateTime? backupTakenAt,
  }) async {
    final backupData = jsonDecode(backupJson) as Map<String, dynamic>;
    _validateBackup(backupData);

    Future<void> doRestore() async {
      await orderRepository.clearAll();
      await measurementRepository.clearAll();
      await customerRepository.clearAll();

      final boxes = backupData[_boxesKey] as Map<String, dynamic>;

      await _restoreCustomers(boxes, customerRepository);
      await _restoreOrders(boxes, orderRepository);
      await _restoreMeasurements(boxes, measurementRepository);
      await _restoreSettings(boxes, settingsRepository, backupTakenAt);
      if (measurementFieldRepository != null) {
        await _restoreMeasurementFields(boxes, measurementFieldRepository);
      }
    }

    await SqliteDatabase.withForeignKeysDisabled(doRestore);

    // Mark media as owed and start the background sweep without awaiting it, so
    // the caller can proceed into the app. The flag makes the download resume
    // on the next launch if this run is interrupted.
    await RestoreMediaState.markPending();
    unawaited(MediaHydrationService.hydrate());
  }

  static Future<void> _restoreCustomers(
    Map<String, dynamic> boxes,
    CustomerRepository customerRepository,
  ) async {
    final customersList = boxes[_customersKey] as List?;
    if (customersList == null) return;

    for (var json in customersList) {
      final customer = Customer.fromJson(json as Map<String, dynamic>);
      await customerRepository.addCustomer(customer);
    }
  }

  static Future<void> _restoreOrders(
    Map<String, dynamic> boxes,
    OrderRepository orderRepository,
  ) async {
    final ordersList = boxes[_ordersKey] as List?;
    if (ordersList == null) return;

    final appDir = await getApplicationDocumentsDirectory();
    final localImagesDir = '${appDir.path}/${AppConstants.imagesFolderName}';
    final audioDir = (await AudioBackupRecorder.backupsDirectory()).path;

    for (var json in ordersList) {
      var order = Order.fromJson(json as Map<String, dynamic>);
      // Fix image paths to point to current device's directory.
      if (order.imagePaths.isNotEmpty) {
        order = order.copyWith(
          imagePaths: order.imagePaths
              .map((path) => '$localImagesDir/${path.split('/').last}')
              .toList(),
        );
      }
      // Same for audio: downloaded into audio_backups/ on this device.
      if (order.audioFilePaths.isNotEmpty) {
        order = order.copyWith(
          audioFilePaths: order.audioFilePaths
              .map((path) => '$audioDir/${path.split('/').last}')
              .toList(),
        );
      }
      await orderRepository.addOrder(order);
    }
  }

  static Future<void> _restoreMeasurements(
    Map<String, dynamic> boxes,
    MeasurementRepository measurementRepository,
  ) async {
    final measurementsList = boxes[_measurementsKey] as List?;
    if (measurementsList == null) return;

    // Audio is downloaded into audio_backups/ after restore; point each
    // measurement's recordings there on THIS device (like image paths).
    final audioDir = (await AudioBackupRecorder.backupsDirectory()).path;

    for (var json in measurementsList) {
      var measurement = Measurement.fromJson(json as Map<String, dynamic>);
      if (measurement.audioFilePaths.isNotEmpty) {
        final rewritten = measurement.audioFilePaths
            .map((p) => '$audioDir/${p.split('/').last}')
            .toList();
        measurement = measurement.copyWith(audioFilePaths: rewritten);
      }
      await measurementRepository.addMeasurement(measurement);
    }
  }

  /// Wipe + re-insert the predefined measurement fields list. Backups created
  /// before this feature won't have the key — in that case we leave the
  /// existing fields alone (the first-run seeder will fill them on next open
  /// if the table is empty).
  static Future<void> _restoreMeasurementFields(
    Map<String, dynamic> boxes,
    MeasurementFieldRepository repository,
  ) async {
    final raw = boxes[_measurementFieldsKey];
    if (raw is! List) return;
    final fields = <MeasurementField>[
      for (final item in raw)
        if (item is Map)
          MeasurementField.fromJson(Map<String, dynamic>.from(item)),
    ];
    if (fields.isEmpty) return;
    await repository.replaceAll(fields);
  }

  static Future<void> _restoreSettings(
    Map<String, dynamic> boxes,
    SettingsRepository settingsRepository,
    DateTime? backupTakenAt,
  ) async {
    final settingsJson = boxes[_settingsKey] as Map<String, dynamic>?;
    if (settingsJson == null) return;

    final settings = AppSettings.fromJson(settingsJson);
    // The snapshot's lastBackupTime is from the backup *before* this one, so
    // prefer when this backup was actually taken (Drive modifiedTime).
    final safeSettings = settings.copyWith(
      autoBackupEnabled: false,
      lastBackupTime: backupTakenAt ?? settings.lastBackupTime,
      lastBackupStatus: backupTakenAt != null ? 'success' : null,
      lastBackupError: backupTakenAt != null ? '' : null,
    );
    await settingsRepository.saveSettings(safeSettings);
  }

  static void _validateBackup(Map<String, dynamic> backupData) {
    if (!backupData.containsKey(_versionKey)) {
      throw Exception('Invalid backup: missing version');
    }

    if (!backupData.containsKey(_boxesKey)) {
      throw Exception('Invalid backup: missing boxes');
    }

    final version = backupData[_versionKey] as String;
    if (version != _backupVersion) {
      throw Exception('Incompatible backup version: $version (expected $_backupVersion)');
    }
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
