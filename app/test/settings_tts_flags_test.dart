import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stitch_lane_app/backend/backend.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SqliteDatabase.databaseNameForTesting = 'test_settings_tts_flags.db';
  });

  setUp(() => SqliteDatabase.deleteDb());
  tearDown(() => SqliteDatabase.deleteDb());

  test('auto-play is OFF by default, voice replies stay ON', () {
    final s = AppSettings();
    expect(s.ttsAutoPlay, isFalse);
    expect(s.ttsEnabled, isTrue);
  });

  test('flags survive a save/load round trip through the real database', () async {
    final repo = SqliteSettingsRepository();
    await repo.saveSettings(AppSettings().copyWith(ttsAutoPlay: true, ttsEnabled: false));
    final loaded = await repo.getSettings();
    expect(loaded.ttsAutoPlay, isTrue);
    expect(loaded.ttsEnabled, isFalse);

    await repo.saveSettings(loaded.copyWith(ttsAutoPlay: false));
    expect((await repo.getSettings()).ttsAutoPlay, isFalse);
  });

  test('flags survive the JSON used by backups', () {
    final restored = AppSettings.fromJson(
        AppSettings().copyWith(ttsAutoPlay: true).toJson());
    expect(restored.ttsAutoPlay, isTrue);
    // A backup written before the setting existed defaults to off.
    expect(AppSettings.fromJson({}).ttsAutoPlay, isFalse);
  });

  test('upgrading a v15 database adds the column with auto-play off', () async {
    // Open at the real path as an old v15 install would have it.
    final path = await SqliteDatabase.databasePath;
    final old = await databaseFactory.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 15,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE settings (
                key TEXT PRIMARY KEY,
                due_date_warning_threshold INTEGER NOT NULL DEFAULT 3,
                pending_orders_reminder_enabled INTEGER NOT NULL DEFAULT 0,
                pending_orders_reminder_time TEXT NOT NULL DEFAULT '08:30',
                auto_backup_enabled INTEGER NOT NULL DEFAULT 0,
                auto_backup_time TEXT NOT NULL DEFAULT '03:00',
                last_backup_time TEXT,
                debug_logs_enabled INTEGER NOT NULL DEFAULT 1,
                ai_chat_model TEXT,
                ai_formatting_model TEXT,
                last_backup_status TEXT,
                last_backup_error TEXT,
                stt_model TEXT,
                tts_speaker TEXT,
                tts_enabled INTEGER NOT NULL DEFAULT 1,
                enabled_languages TEXT,
                primary_language TEXT,
                common_garment_headings TEXT
              )
            ''');
          },
        ));
    await old.close();

    final db = await SqliteDatabase.database; // opens at v16 → runs onUpgrade
    final cols = await db.rawQuery('PRAGMA table_info(settings)');
    expect(cols.map((c) => c['name']), contains('tts_auto_play'));
  });
}
