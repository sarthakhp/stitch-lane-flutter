import 'dart:convert';

/// Thrown when a backup would overwrite the cloud copy with an empty dataset
/// (zero customers AND zero orders). This protects against the classic
/// data-loss footgun: a fresh sign-in / reinstall starts with an empty local
/// database, and an auto- or manual backup firing before any data exists would
/// clobber the good Drive backup with nothing.
///
/// This is NOT a failure — callers should treat it as "skipped, nothing to back
/// up" (auto-backup) or a gentle nudge (manual backup), never as an error.
class EmptyBackupException implements Exception {
  const EmptyBackupException();

  @override
  String toString() =>
      'EmptyBackupException: refusing to back up an empty dataset '
      '(0 customers and 0 orders) — the existing backup is left untouched.';
}

/// The single source of truth for "is this dataset too empty to back up?".
///
/// The rule lives here so the early UX checks (auto/manual backup runners) and
/// the hard last-line-of-defense inside `DriveService.uploadBackup` all agree.
/// It deliberately does NOT touch the local zip export path: exporting an empty
/// dataset to a user-named file can't overwrite anything, so it stays allowed.
class BackupGuard {
  const BackupGuard._();

  /// True when there's nothing worth backing up: no customers AND no orders.
  /// Measurements hang off customers/orders, so this pair is sufficient.
  static bool isEmpty(int customerCount, int orderCount) =>
      customerCount == 0 && orderCount == 0;

  /// Reads the customer/order counts embedded in a backup JSON payload (under
  /// `metadata.customerCount` / `metadata.orderCount`, written by
  /// `BackupService.createBackup`) and reports whether it's an empty backup.
  ///
  /// Fail-OPEN by design: if the metadata is missing or the payload can't be
  /// parsed we return `false` (treat as non-empty) so a format change can never
  /// silently block legitimate backups. We only block when we can POSITIVELY
  /// confirm both counts are present and both zero.
  /// Customers + orders recorded in a backup payload's metadata, or null when
  /// it can't be read (callers then fail open, as in [isEmptyBackupJson]).
  static int? itemCountFromJson(String backupJson) {
    try {
      final data = jsonDecode(backupJson);
      if (data is! Map<String, dynamic>) return null;
      final metadata = data['metadata'];
      if (metadata is! Map<String, dynamic>) return null;
      final customers = metadata['customerCount'];
      final orders = metadata['orderCount'];
      if (customers is! num || orders is! num) return null;
      return customers.toInt() + orders.toInt();
    } catch (_) {
      return null;
    }
  }

  static bool isEmptyBackupJson(String backupJson) {
    try {
      final data = jsonDecode(backupJson);
      if (data is! Map<String, dynamic>) return false;
      final metadata = data['metadata'];
      if (metadata is! Map<String, dynamic>) return false;

      final customerCount = metadata['customerCount'];
      final orderCount = metadata['orderCount'];
      // Both counts must be explicitly present to make a confident call.
      if (customerCount is! num || orderCount is! num) return false;

      return isEmpty(customerCount.toInt(), orderCount.toInt());
    } catch (_) {
      return false;
    }
  }
}

/// Thrown when a backup would replace a much bigger cloud backup with a much
/// smaller dataset (e.g. a half-synced fresh install, or a bug that dropped
/// rows). Unlike an empty dataset this can be legitimate (the user deleted
/// lots of data on purpose), so the manual flow asks for confirmation and
/// retries with `allowShrink`; auto-backup pauses and tells the user.
class SuspiciousShrinkException implements Exception {
  final int previousItems;
  final int newItems;
  const SuspiciousShrinkException(this.previousItems, this.newItems);

  @override
  String toString() =>
      'SuspiciousShrinkException: this backup has $newItems customers and '
      'orders, but the existing backup has $previousItems.';
}

extension BackupShrinkGuard on BackupGuard {
  /// Backups smaller than this are never treated as a suspicious shrink;
  /// a small shop legitimately goes from 6 to 2 items.
  static const int minItemsToProtect = 20;

  /// A new backup is suspicious when the old one was substantial and the new
  /// one is less than half of it. Counts are customers + orders.
  static bool isSuspiciousShrink({
    required int previousItems,
    required int newItems,
  }) =>
      previousItems >= minItemsToProtect && newItems * 2 < previousItems;
}
