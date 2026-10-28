import 'package:sqflite/sqflite.dart';
import '../../constants/app_constants.dart';
import '../models/app_settings.dart';
import '../models/customer.dart';
import '../models/measurement.dart';
import '../models/measurement_field.dart';
import '../models/order.dart';
import '../repositories/sqlite_customer_repository.dart';
import '../repositories/sqlite_measurement_field_repository.dart';
import '../repositories/sqlite_measurement_repository.dart';
import '../repositories/sqlite_order_repository.dart';
import '../repositories/sqlite_settings_repository.dart';
import '../repositories/sync_outbox.dart';
import 'sqlite_database.dart';

/// Everything a backup contains, read or written as one unit.
class BackupData {
  final List<Customer> customers;
  final List<Order> orders;
  final List<Measurement> measurements;
  /// Null on restore means "the backup has no settings; keep the current ones".
  final AppSettings? settings;
  final List<MeasurementField> measurementFields;

  const BackupData({
    required this.customers,
    required this.orders,
    required this.measurements,
    required this.settings,
    required this.measurementFields,
  });
}

/// Transactional access for backup and restore.
///
/// Why this bypasses the per-entity repositories: they each open their own
/// short operation, so a backup read across four repositories can see a mix of
/// before/after states, and a restore (clear, then insert one by one) can be
/// interrupted halfway and leave the user with a half-empty database. Here
/// both directions run inside ONE transaction: a backup is a consistent
/// snapshot, and a restore either fully replaces the data or changes nothing.
class BackupDataAccess {
  BackupDataAccess._();

  /// Reads all backed-up tables from a single consistent snapshot.
  static Future<BackupData> readAll() async {
    final db = await SqliteDatabase.database;
    return db.transaction((txn) async {
      final customers = await txn.query('customers');
      final orders = await txn.query('orders');
      final measurements = await txn.query('measurements');
      final settings = await txn.query('settings',
          where: 'key = ?', whereArgs: [AppConstants.settingsKey]);
      final fields =
          await txn.query('measurement_fields', orderBy: 'sort_order ASC');

      return BackupData(
        customers: customers.map(SqliteCustomerRepository.fromMap).toList(),
        orders: orders.map(SqliteOrderRepository.fromMap).toList(),
        measurements:
            measurements.map(SqliteMeasurementRepository.fromMap).toList(),
        settings: settings.isEmpty
            ? AppSettings()
            : SqliteSettingsRepository.fromMap(settings.first),
        measurementFields:
            fields.map(SqliteMeasurementFieldRepository.fromMap).toList(),
      );
    });
  }

  /// Replaces customers, orders, measurements and settings with [data] in one
  /// transaction; if anything throws, nothing is changed.
  ///
  /// Measurement fields are only replaced when [data] has some: older backups
  /// have none, and restoring one must not wipe the user's configured fields.
  /// Every restored row is also queued for sync, exactly as a normal write.
  static Future<void> replaceAll(BackupData data) async {
    await SqliteDatabase.withForeignKeysDisabled(() async {
      final db = await SqliteDatabase.database;
      await db.transaction((txn) async {
        await txn.delete('orders');
        await txn.delete('measurements');
        await txn.delete('customers');

        for (final c in data.customers) {
          await txn.insert('customers', SqliteCustomerRepository.toMap(c),
              conflictAlgorithm: ConflictAlgorithm.replace);
          await SyncOutbox.enqueueOn(
              txn, 'customers', c.id, SyncOutbox.opUpsert);
        }
        for (final o in data.orders) {
          await txn.insert('orders', SqliteOrderRepository.toMap(o),
              conflictAlgorithm: ConflictAlgorithm.replace);
          await SyncOutbox.enqueueOn(txn, 'orders', o.id, SyncOutbox.opUpsert);
        }
        for (final m in data.measurements) {
          await txn.insert('measurements', SqliteMeasurementRepository.toMap(m),
              conflictAlgorithm: ConflictAlgorithm.replace);
          await SyncOutbox.enqueueOn(
              txn, 'measurements', m.id, SyncOutbox.opUpsert);
        }

        final settings = data.settings;
        if (settings != null) {
          await txn.insert('settings', SqliteSettingsRepository.toMap(settings),
              conflictAlgorithm: ConflictAlgorithm.replace);
        }

        if (data.measurementFields.isNotEmpty) {
          await txn.delete('measurement_fields');
          for (final f in data.measurementFields) {
            await txn.insert(
                'measurement_fields', SqliteMeasurementFieldRepository.toMap(f));
          }
        }
      });
    });
  }
}
