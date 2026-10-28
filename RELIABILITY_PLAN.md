# Reliability plan: login, backup, restore (and the rest)

Principles: (1) a customer's data is never lost, (2) the app never blocks on the network,
(3) AI is an enhancement, not a dependency. Audit date 2026-10-14, from reading the code.

## Already strong
- Local SQLite is the source of truth; single-writer sync with an outbox.
- Backup guard refuses an *empty* upload; local snapshots exist; restore takes a snapshot first.
- Auth state is derived from one stream with a cold-start grace period (no login-screen flash).
- Drive auth is isolated from app identity: reconnecting Drive can never sign the user out.
- Crashlytics, force-update gate, AI kill switch.

## Fixed in this pass
| Area | Problem | Fix |
|---|---|---|
| Restore | Wiped customers/orders/measurements first, then parsed and inserted. A corrupt record mid-way left the user with a half-empty DB. | `BackupService.restoreBackup` parses everything into models first (`_RestorePlan`); bad data now throws while data is intact. Test: `test/restore_safety_test.dart`. |
| Restore | If the safety snapshot failed, restore continued anyway ("restore continues"). This path already caused a production data-loss event. | With local data present, restore now stops and asks for explicit confirmation that there is no way back. |
| Sign-out | Wipes all local data after two generic confirms, with no hint of how much is unbacked. | The second dialog now shows the age of the last backup (or "no backup yet"). |
| Drive backup | One file overwritten in place: a single bad upload replaced the only copy. No post-upload check. | The previous copy is kept as `stitch_genie_backup_prev.json` before every overwrite (best effort), and the stored size is verified against what was sent. |
| CI | Every push to main built and shipped with no analyze or tests. | `flutter analyze --no-fatal-infos` and `flutter test` now gate the build. |

## Fixed in the second pass (backup/restore hardening)
| Area | Change |
|---|---|
| Atomic restore | `BackupDataAccess.replaceAll` (`backend/database/backup_data_access.dart`) clears and refills customers, orders, measurements, settings and fields in ONE SQLite transaction. A failure at any point rolls everything back. Test: duplicate field ids force a late failure and the original data is intact. |
| Consistent backup | `BackupDataAccess.readAll` reads every table in one transaction, so a backup is a single snapshot even if the app writes meanwhile. |
| Format versioning | `BackupFormat` (`domain/services/backup_format.dart`): every backup carries `formatVersion`; old files are upgraded by a step chain; files from a NEWER app are refused with a clear message; the real app version is recorded. Legacy v1 files (no `formatVersion`) are tested to restore. |
| Shrink guard | An upload that would replace a backup of 20+ items with under half as many is refused. Manual backup asks for confirmation; auto backup pauses and records why. The item count is stored on the Drive file (`appProperties`), so no download is needed. Unknown counts never block a backup. |
| Previous-backup restore | Backup & Restore screen has "Restore previous backup" (the copy kept before the latest upload). |
| Safety snapshot | Settings restore now also takes the local snapshot first and stops if it fails (previously only the sign-in restore screen did). |
| Sign-out | The final dialog also shows how many changes have not synced yet. |
| API cleanup | `BackupService.createBackup()` / `restoreBackup(json)` no longer take repositories (they were bypassed by the transactional layer); 5 call sites updated. Test seam `BackupService.afterRestore` keeps tests off the network. |

Tests: `backup_data_access_test.dart` (9, real SQLite), `backup_format_test.dart` (4), shrink-guard cases in `backup_guard_test.dart`.

## Remaining (by priority)

### P0
~~1. **Restore from the previous Drive copy.** The `_prev` file exists now but there is no UI to restore it. Add "Restore previous backup" to the restore screen.~~ (done)
~~2. **Truly atomic restore.** Wrap clear + insert in one SQLite transaction (repositories need a transaction-aware variant). Today a process kill mid-insert still leaves a partial DB (the snapshot is the safety net).~~ (done)
~~3. **Consistent backup read.** `createBackup` reads four tables with separate queries; read them inside one read transaction.~~ (done)
~~4. **Shrink guard.** The guard only blocks 0 customers and 0 orders. Also block (or confirm) an upload that drops counts by more than ~50% versus the existing backup.~~ (done)
~~5. **Backup format versioning.** `_validateBackup` requires `version == '1.0.0'` exactly, so any future format change makes every old backup unrestorable. Add a version-to-version upgrader and put the real app version in the file (`_appVersion` is a hard-coded constant).~~ (done)

### P1
6. **Login resilience.** Google is the only identity provider. Add a second path (email link or phone OTP) and a documented recovery for a lost or locked Google account.
7. **Block (not just warn) sign-out on unsynced data.** The dialog now shows the unsynced count and backup age; consider refusing or forcing "back up now" when the outbox is non-empty.
8. **Re-enable auto backup after restore.** Restore forces `autoBackupEnabled = false`; nothing prompts the user to turn it back on, so a silent multi-week backup gap is possible.
9. **Memory.** The whole DB is one in-memory JSON string; large shops will hit OOM. Stream or chunk the backup, or use gzip and per-table files.
10. **Scheduled restore drills.** Periodically download the latest backup, parse it in memory (dry run) and report counts, so a bad backup is discovered before it is needed.
11. **Alerting.** Alert on repeated backup failures (`lastBackupStatus`), Drive re-auth needed for more than 3 days, and worker deduct failures.

### P2
12. Backup retention (daily x7, weekly x4) instead of current + previous.
13. Integration tests: kill the app mid-restore and mid-sync and assert no data loss.
14. Play staged rollouts and remote feature flags for risky changes.

## Notes
- Restore tests need `path_provider_platform_interface` as an explicit dev dependency (currently a transitive one; the analyzer reports an info).
- The first CI run with the new gate may reveal environment issues (for example SQLite on the runner); if so, fix the runner, not the gate.

- The zip import path (`backup_import_service.dart`) still clears and refills table by table with its own manual rollback; move it onto `BackupDataAccess.replaceAll` too.
