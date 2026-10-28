import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/backend/database/backup_data_access.dart';
import 'package:stitch_lane_app/backend/repositories/sync_outbox.dart';
import 'package:stitch_lane_app/domain/services/backup_format.dart';
import 'package:stitch_lane_app/domain/services/backup_service.dart';
import 'package:stitch_lane_app/domain/services/sync/sync_config.dart';

class _FakePathProvider extends PathProviderPlatform {
  final String dir;
  _FakePathProvider(this.dir);
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

Customer customer(String id) =>
    Customer(id: id, name: 'name-$id', created: DateTime(2026, 1, 1));

Order order(String id, String customerId) => Order(
      id: id,
      customerId: customerId,
      title: 'title-$id',
      dueDate: DateTime(2026, 2, 1),
      created: DateTime(2026, 1, 1),
      value: 100,
    );

Measurement measurement(String id, String customerId) => Measurement(
      id: id,
      customerId: customerId,
      description: 'm-$id',
      created: DateTime(2026, 1, 1),
      modified: DateTime(2026, 1, 1),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final customers = SqliteCustomerRepository();
  final orders = SqliteOrderRepository();
  final measurements = SqliteMeasurementRepository();
  final fields = SqliteMeasurementFieldRepository();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SqliteDatabase.databaseNameForTesting = 'test_backup_data_access.db';
    PathProviderPlatform.instance =
        _FakePathProvider(Directory.systemTemp.createTempSync('backup_test').path);
    BackupService.afterRestore = () async {};
  });

  setUp(() async {
    await SqliteDatabase.deleteDb();
    SyncConfig.setEnabled(true);
  });

  tearDown(() async {
    SyncConfig.setEnabled(false);
    await SqliteDatabase.deleteDb();
  });

  Future<void> seedOriginal() async {
    await customers.addCustomer(customer('orig-c'));
    await orders.addOrder(order('orig-o', 'orig-c'));
    await measurements.addMeasurement(measurement('orig-m', 'orig-c'));
    await fields.add(MeasurementField(id: 'orig-f', label: 'Orig', sortOrder: 0));
  }

  BackupData incoming({List<MeasurementField> fieldList = const [], AppSettings? settings}) =>
      BackupData(
        customers: [customer('new-c')],
        orders: [order('new-o', 'new-c')],
        measurements: [measurement('new-m', 'new-c')],
        settings: settings,
        measurementFields: fieldList,
      );

  test('readAll returns exactly what is stored', () async {
    await seedOriginal();
    final data = await BackupDataAccess.readAll();
    expect(data.customers.map((c) => c.id), ['orig-c']);
    expect(data.orders.map((o) => o.id), ['orig-o']);
    expect(data.measurements.map((m) => m.id), ['orig-m']);
    expect(data.measurementFields.map((f) => f.id), ['orig-f']);
  });

  test('replaceAll swaps the data and queues every row for sync', () async {
    await seedOriginal();
    await SyncOutbox.clear();

    await BackupDataAccess.replaceAll(incoming());

    expect((await customers.getAllCustomers()).map((c) => c.id), ['new-c']);
    expect((await orders.getAllOrders()).map((o) => o.id), ['new-o']);
    expect((await measurements.getAllMeasurements()).map((m) => m.id), ['new-m']);
    final queued = (await SyncOutbox.pending()).map((r) => '${r.collection}/${r.entityId}');
    expect(queued, containsAll(['customers/new-c', 'orders/new-o', 'measurements/new-m']));
  });

  test('a failure part-way rolls EVERYTHING back (restore is all-or-nothing)', () async {
    await seedOriginal();

    // Two fields with the same primary key make the last insert fail, after
    // customers/orders/measurements were already replaced inside the txn.
    final bad = incoming(fieldList: [
      MeasurementField(id: 'dup', label: 'A', sortOrder: 0),
      MeasurementField(id: 'dup', label: 'B', sortOrder: 1),
    ]);

    await expectLater(BackupDataAccess.replaceAll(bad), throwsA(anything));

    expect((await customers.getAllCustomers()).map((c) => c.id), ['orig-c']);
    expect((await orders.getAllOrders()).map((o) => o.id), ['orig-o']);
    expect((await measurements.getAllMeasurements()).map((m) => m.id), ['orig-m']);
    expect((await fields.getAll()).map((f) => f.id), ['orig-f']);
  });

  test('an old backup (no fields, no settings) keeps the current fields and settings', () async {
    await seedOriginal();
    await SqliteSettingsRepository().saveSettings(AppSettings(dueDateWarningThreshold: 7));

    await BackupDataAccess.replaceAll(incoming());

    expect((await fields.getAll()).map((f) => f.id), ['orig-f']);
    expect((await SqliteSettingsRepository().getSettings()).dueDateWarningThreshold, 7);
  });

  test('replaceAll with settings and fields replaces both', () async {
    await seedOriginal();
    await BackupDataAccess.replaceAll(incoming(
      fieldList: [MeasurementField(id: 'nf', label: 'New', sortOrder: 0)],
      settings: AppSettings(dueDateWarningThreshold: 9),
    ));
    expect((await fields.getAll()).map((f) => f.id), ['nf']);
    expect((await SqliteSettingsRepository().getSettings()).dueDateWarningThreshold, 9);
  });

  group('BackupService end to end', () {
    test('createBackup then restore into an empty database reproduces the data', () async {
      await seedOriginal();
      final json = await BackupService.createBackup();

      await SqliteDatabase.deleteDb();
      await BackupService.restoreBackup(json);

      expect((await customers.getAllCustomers()).map((c) => c.id), ['orig-c']);
      expect((await orders.getAllOrders()).map((o) => o.id), ['orig-o']);
      expect((await measurements.getAllMeasurements()).map((m) => m.id), ['orig-m']);
      expect((await fields.getAll()).map((f) => f.id), ['orig-f']);
    });

    test('new backups carry the format stamp; a stripped legacy v1 file still restores', () async {
      await seedOriginal();
      final json = await BackupService.createBackup();
      expect(json, contains('"${BackupFormat.formatKey}":${BackupFormat.current}'));

      // Rebuild exactly what a released v1 app wrote: no formatVersion key.
      final legacy = json.replaceAll('"${BackupFormat.formatKey}":${BackupFormat.current},', '');
      expect(legacy, isNot(contains(BackupFormat.formatKey)));

      await SqliteDatabase.deleteDb();
      await BackupService.restoreBackup(legacy);
      expect((await customers.getAllCustomers()).map((c) => c.id), ['orig-c']);
    });

    test('a corrupt backup is rejected and the current data is untouched', () async {
      await seedOriginal();
      const corrupt =
          '{"version":"1.0.0","boxes":{"customers":[],"orders":["not an order"]}}';

      await expectLater(BackupService.restoreBackup(corrupt), throwsA(anything));

      expect((await customers.getAllCustomers()).map((c) => c.id), ['orig-c']);
      expect((await orders.getAllOrders()).map((o) => o.id), ['orig-o']);
    });

    test('a backup from a newer app is refused before anything changes', () async {
      await seedOriginal();
      final future = '{"formatVersion":${BackupFormat.current + 1},"boxes":{}}';

      await expectLater(BackupService.restoreBackup(future),
          throwsA(isA<BackupFormatException>()));
      expect((await customers.getAllCustomers()).map((c) => c.id), ['orig-c']);
    });
  });
}
