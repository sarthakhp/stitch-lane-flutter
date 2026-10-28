import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stitch_lane_app/backend/backend.dart';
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

/// Shared setup for the integration tests: a real SQLite (ffi) database, a
/// scratch documents folder, and no network. Each test file picks its own
/// [dbName] so files can run in parallel without touching each other's data.
class IntegrationKit {
  IntegrationKit(this.dbName);

  final String dbName;
  late final Directory docs;

  /// For files a test creates outside the app's folders (zips). Deleted by
  /// [cleanUp], so tests leave nothing in the system temp folder.
  late final Directory scratch;

  final customers = SqliteCustomerRepository();
  final orders = SqliteOrderRepository();
  final measurements = SqliteMeasurementRepository();
  final settings = SqliteSettingsRepository();

  /// Call once from `setUpAll`.
  void setUpAll() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SqliteDatabase.databaseNameForTesting = dbName;
    scratch = Directory.systemTemp.createTempSync('integration_scratch_');
    docs = Directory('${scratch.path}/docs')..createSync();
    PathProviderPlatform.instance = _FakePathProvider(docs.path);
    // A restore must not start downloading from Drive in tests.
    BackupService.afterRestore = () async {};
  }

  /// Call from `setUp`: an empty, freshly created database.
  ///
  /// [openDatabase] false leaves the file absent, for tests that write an
  /// old-version database file themselves before the app first opens it.
  Future<void> freshDatabase({bool openDatabase = true}) async {
    await SqliteDatabase.deleteDb();
    SyncConfig.setEnabled(false);
    // Photos, recordings, staging and exports from an earlier test.
    for (final e in docs.listSync()) {
      e.deleteSync(recursive: true);
    }
    // The app opens its database at start-up, so on a real phone the file
    // always exists (empty on a fresh install).
    if (openDatabase) await SqliteDatabase.database;
  }

  Future<void> tearDown() => SqliteDatabase.deleteDb();

  /// Call once from `tearDownAll`.
  void cleanUp() {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  }

  /// Path of the database file the app code will open.
  Future<String> get dbFilePath async =>
      '${await databaseFactory.getDatabasesPath()}/$dbName';
}

Customer aCustomer(String id, {String? name, String? phone}) => Customer(
      id: id,
      name: name ?? 'Customer $id',
      phoneNumber: phone,
      created: DateTime(2026, 1, 1),
    );

Order anOrder(
  String id,
  String customerId, {
  int? value = 1000,
  DateTime? due,
  OrderStatus status = OrderStatus.pending,
  List<PaymentEntry> payments = const [],
}) {
  final paid = payments.fold<int>(0, (s, p) => s + p.amount);
  return Order(
    id: id,
    customerId: customerId,
    title: 'Order $id',
    dueDate: due ?? DateTime(2026, 11, 1),
    created: DateTime(2026, 10, 1),
    value: value,
    status: status,
    payments: payments,
    totalPaidAmount: paid,
  );
}
