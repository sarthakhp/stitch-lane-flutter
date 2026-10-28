import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stitch_lane_app/backend/backend.dart';
import 'package:stitch_lane_app/domain/services/backup_service.dart';

import 'integration_kit.dart';

/// The upgrade every existing install goes through when it opens a new build.
/// It runs the app's real migration code (not a copy of it) on a database
/// created with the real v13 schema from the June release, holding data of the
/// shape the app really writes.
void main() {
  final kit = IntegrationKit('test_db_upgrade.db');
  setUpAll(kit.setUpAll);
  tearDownAll(kit.cleanUp);
  setUp(() => kit.freshDatabase(openDatabase: false));
  tearDown(kit.tearDown);

  final v13Schema = File('test/fixtures/db_schema_v13.sql')
      .readAsStringSync()
      .split(';')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  /// Writes a v13 database file holding a small realistic shop.
  Future<void> seedV13() async {
    final path = await kit.dbFilePath;
    final db = await openDatabase(path, version: 13, onCreate: (db, _) async {
      for (final sql in v13Schema) {
        await db.execute(sql);
      }
    });
    await db.insert('customers', {
      'id': 'c1',
      'name': 'મીના પટેલ', // Gujarati: must survive byte for byte
      'phone_number': '9820011111',
      'description': 'regular',
      'created': '2026-03-01T10:00:00.000',
    });
    await db.insert('customers', {
      'id': 'c2',
      'name': 'Priya Shah',
      'created': '2026-03-02T10:00:00.000',
    });
    await db.insert('orders', {
      'id': 'o1',
      'customer_id': 'c1',
      'title': 'Blouse',
      'due_date': '2026-11-01T00:00:00.000',
      'description': '- **Fabric:** silk',
      'created': '2026-10-01T10:00:00.000',
      'status': 'ready',
      'value': 800,
      'is_paid': 0,
      'image_paths': '["/old/device/images/a.jpg"]',
      'payments':
          '[{"id":"p1","date":"2026-10-05T00:00:00.000","amount":300}]',
      'total_paid_amount': 300,
    });
    await db.insert('orders', {
      'id': 'o2',
      'customer_id': 'c2',
      'due_date': '2026-11-05T00:00:00.000',
      'created': '2026-10-02T10:00:00.000',
      'value': null, // price not decided
    });
    await db.insert('measurements', {
      'id': 'm1',
      'customer_id': 'c1',
      'description': '### Blouse\n- **Bust:** 38',
      'created': '2026-03-01T10:00:00.000',
      'modified': '2026-03-01T10:00:00.000',
    });
    await db.insert('settings', {
      'key': 'app_settings',
      'auto_backup_enabled': 1,
      'auto_backup_time': '02:15',
      'last_backup_time': '2026-10-27T03:00:00.000',
      'last_backup_status': 'success',
      'ai_chat_model': 'gemini-3.1-flash-lite',
      'tts_speaker': 'shubh',
    });
    await db.close();
  }

  test('the database reports the current version after the upgrade', () async {
    await seedV13();
    final db = await SqliteDatabase.database;
    final version =
        (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
    expect(version, greaterThanOrEqualTo(16));
  });

  test('every customer, order and measurement survives, byte for byte', () async {
    await seedV13();

    final customers = await kit.customers.getAllCustomers();
    expect(customers.map((c) => c.name), containsAll(['મીના પટેલ', 'Priya Shah']));
    expect(customers.firstWhere((c) => c.id == 'c1').phoneNumber, '9820011111');

    final blouse = (await kit.orders.getOrderById('o1'))!;
    expect(blouse.status, OrderStatus.ready);
    expect(blouse.value, 800);
    expect(blouse.totalPaidAmount, 300);
    expect(blouse.outstanding, 500);
    expect(blouse.payments.single.amount, 300);
    expect(blouse.imagePaths, ['/old/device/images/a.jpg']);
    expect(blouse.description, '- **Fabric:** silk');

    final undecided = (await kit.orders.getOrderById('o2'))!;
    expect(undecided.value, isNull, reason: '"price not decided" must stay null');

    final m = await kit.measurements.getMeasurementsByCustomerId('c1');
    expect(m.single.description, contains('Bust'));
  });

  test('settings are kept and the new ones start with safe defaults', () async {
    await seedV13();
    final s = await kit.settings.getSettings();

    expect(s.autoBackupEnabled, isTrue);
    expect(s.autoBackupTime, '02:15');
    expect(s.lastBackupStatus, 'success');
    expect(s.aiChatModel, 'gemini-3.1-flash-lite');

    expect(s.ttsEnabled, isTrue);
    expect(s.ttsAutoPlay, isFalse, reason: 'spoken replies cost money: opt in');
    expect(s.enabledLanguages, isNotEmpty);
  });

  test('an upgraded database has exactly the same shape as a brand-new one',
      () async {
    // Catches a migration that forgets a column the fresh-install schema has.
    Future<Map<String, Set<String>>> shape() async {
      final db = await SqliteDatabase.database;
      final tables = (await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"))
          .map((r) => r['name'] as String);
      return {
        for (final t in tables)
          t: {
            for (final c in await db.rawQuery('PRAGMA table_info($t)'))
              '${c['name']}:${c['type']}:${c['notnull']}:${c['dflt_value']}',
          },
      };
    }

    final fresh = await shape(); // created by onCreate at the current version
    await SqliteDatabase.deleteDb();
    await seedV13();
    final upgraded = await shape(); // produced by the migration chain

    expect(upgraded.keys.toSet(), fresh.keys.toSet(), reason: 'same tables');
    for (final table in fresh.keys) {
      expect(upgraded[table], fresh[table], reason: 'columns of $table');
    }
  });

  test('a backup of the upgraded database restores into a new phone', () async {
    await seedV13();
    final backup = await BackupService.createBackup();

    await SqliteDatabase.deleteDb(); // "new phone"
    await BackupService.restoreBackup(backup);

    expect((await kit.customers.getAllCustomers()).length, 2);
    expect((await kit.orders.getAllOrders()).length, 2);
    expect((await kit.orders.getOrderById('o1'))!.outstanding, 500);
  });

  test('a backup file made by the old v13 app still restores', () async {
    // What the June/September release wrote: no formatVersion, none of the
    // newer settings keys.
    const legacy = '''
    {"version":"1.0.0","timestamp":"2026-09-01T10:00:00.000","boxes":{
      "customers":[{"id":"c9","name":"Old Customer","created":"2026-01-01T00:00:00.000"}],
      "orders":[{"id":"o9","customerId":"c9","dueDate":"2026-12-01T00:00:00.000",
                 "created":"2026-01-01T00:00:00.000","value":500}],
      "measurements":[],
      "settings":{"autoBackupEnabled":true,"autoBackupTime":"03:00"}
    },"metadata":{"customerCount":1,"orderCount":1,"measurementCount":0}}
    ''';
    await BackupService.restoreBackup(legacy);

    expect((await kit.customers.getCustomerById('c9'))!.name, 'Old Customer');
    expect((await kit.orders.getOrderById('o9'))!.value, 500);
    final s = await kit.settings.getSettings();
    expect(s.autoBackupEnabled, isFalse, reason: 'a restore switches it off');
    expect(s.ttsEnabled, isTrue);
  });
}
