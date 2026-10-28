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
~~6. **Login resilience.**~~ **Not built: needs a decision and Firebase console work.** Google is the only identity provider. A second path (email link or phone OTP) means enabling that provider in the Firebase console (phone auth needs SMS billing setup; email link needs an authorised domain) and a new login UI. Until then the recovery for a lost Google account is the zip export plus the Drive backup restored on a new account.
~~7. **Block sign-out on unsynced data.**~~ (done) `SignOutGuard`: if the last backup is over a day old, there is none, or changes have not synced, sign-out first offers "Back up now" (a completed backup holds every local row, including unsynced ones) with "Sign out anyway" still possible.
~~8. **Re-enable auto backup after restore.**~~ (done) `BackupHealth` shows "Auto backup is off" on the home card once the data goes stale, with a one-tap "Turn on auto backup" (`AutoBackupToggle`). Not shown while the backup is fresh, so a restore does not nag.
~~9. **Memory.**~~ The data JSON is small (well under a few MB) and stays as is. The real memory risk was the zip export/import of photos and recordings (hundreds of MB): rebuilt to stream from and to disk, with checksums, safe names and verification before anything changes. See `BACKUP_ZIP_DESIGN.md`.
~~10. **Scheduled restore drills.**~~ (done) `BackupDrill` reads the latest Drive backup like a restore would, without touching the database. Runs about weekly in the background and on demand from Backup & Restore -> "Check my backup". A bad result goes to Crashlytics as `BACKUP_DRILL_FAILED`.
~~11. **Alerting.**~~ (done) `BackupAlerts` reports `BACKUP_ALERT` to Crashlytics (at most once a day per device) when backups have failed for a day or more; a Drive sign-in problem only after three days. The user sees the same state on the home card. Worker deduct failures are logged in the Worker (`wrangler tail`); there is no push alert for them.

### P2
~~12. Backup retention.~~ (done) After each good upload Drive keeps a dated copy; `BackupRetention` prunes to one per day for 7 days plus the newest of each week for 4 more. "Restore an older backup" on Backup & Restore lists them.
~~13. Integration tests.~~ (done for restore and import) `test/integration/restore_and_import_test.dart`: unreadable and half-readable backups, a failure inside the database step, bad and wrong-version zips; every one leaves the data unchanged. Sync push/pull interruption is covered by the existing `sync_*` tests.
14. Play staged rollouts: a Play Console setting, not code. Remote switches that already exist: `app_config/min_version` (force update), `app_config/ai_config` (model), the AI kill switch.

## Notes
- The zip import now goes through the same atomic restore as Drive (safety snapshot first, media written before the swap).
- `path_provider_platform_interface` is now an explicit dev dependency.
- Run everything with `scripts/check.sh`; CI runs it on every push and PR (`.github/workflows/ci.yml`).
