import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../../backend/backend.dart';
import '../../utils/app_logger.dart';
import 'audio_backup_recorder.dart';
import 'backup_safety/backup_drill.dart';
import 'backup_service.dart';
import 'backup_zip/backup_zip_reader.dart';
import 'backup_zip/media_placer.dart';
import 'image_storage_service.dart';

class BackupImportResult {
  final bool success;
  final String? error;
  final Map<String, dynamic>? metadata;

  BackupImportResult._({required this.success, this.error, this.metadata});

  factory BackupImportResult.success(Map<String, dynamic> metadata) =>
      BackupImportResult._(success: true, metadata: metadata);

  factory BackupImportResult.failed(String error) =>
      BackupImportResult._(success: false, error: error);

  factory BackupImportResult.cancelled() =>
      BackupImportResult._(success: false, error: null);
}

/// Imports a backup zip. See BACKUP_ZIP_DESIGN.md for the reasoning; in short:
/// nothing on the phone changes until the whole zip has been verified, local
/// files are never destroyed, memory use is one file at a time, and the data
/// swap is a single transaction.
class BackupImportService {
  BackupImportService._();

  /// Rewrites a media path stored on the (possibly different) source device to
  /// this device's [dir], keyed by file name — so images and audio restore
  /// correctly regardless of the original install's absolute paths.
  static String localMediaPath(String dir, String storedPath) =>
      '$dir/${storedPath.split('/').last}';

  /// Folder the files are verified in before they are moved into place.
  static Future<Directory> _stagingDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/import_staging');
  }

  /// A kill during an earlier import can leave staged files behind; they are
  /// only ever copies, so they are simply removed.
  static Future<void> _clearStaging() async {
    try {
      final dir = await _stagingDir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      AppLogger.warning('BackupImport: could not clear staging: $e');
    }
  }

  /// Step 1: Pick a zip file. Returns null if user cancels.
  static Future<String?> pickZipFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    return result?.files.single.path;
  }

  /// The picker copies the chosen file into the app's cache first; a 270 MB
  /// backup would otherwise sit there until the OS cleans it.
  static Future<void> releasePickedFile() async {
    try {
      await FilePicker.platform.clearTemporaryFiles();
    } catch (_) {}
  }

  /// Step 2: Check the zip's structure and data (reads no photos, changes
  /// nothing) and return what it holds, for the confirmation dialog.
  static Future<BackupImportResult> validateZip(String zipPath) async {
    OpenedBackupZip? zip;
    try {
      zip = await BackupZipReader.open(zipPath);
      return BackupImportResult.success(_describe(zip, _drill(zip)));
    } on BackupZipException catch (e) {
      return BackupImportResult.failed(e.message);
    } catch (e) {
      return BackupImportResult.failed('The backup could not be read: $e');
    } finally {
      await zip?.close();
    }
  }

  static BackupDrillResult _drill(OpenedBackupZip zip) {
    // Local counts are irrelevant here: the user is deliberately replacing
    // this phone's data, so "smaller than what is on the phone" is no signal.
    final drill = BackupDrill.check(zip.dataJson, localCustomers: 0, localOrders: 0);
    if (!drill.ok) throw BackupZipException(drill.summary);
    return drill;
  }

  static Map<String, dynamic> _describe(OpenedBackupZip zip, BackupDrillResult drill) {
    var version = '', timestamp = '';
    try {
      final top = jsonDecode(zip.dataJson) as Map<String, dynamic>;
      version = '${top['version'] ?? ''}';
      timestamp = '${top['timestamp'] ?? ''}';
    } catch (_) {}
    return {
      'version': version,
      'timestamp': timestamp,
      'customerCount': drill.customers,
      'orderCount': drill.orders,
      'measurementCount': drill.measurements,
      'imageCount': zip.imageCount,
      'audioCount': zip.audioCount,
      'checksummed': zip.manifest != null,
    };
  }

  /// Step 3: Perform the import, after the user confirmed.
  static Future<BackupImportResult> importFromZip(
    String zipPath, {
    void Function(String status)? onProgress,
  }) async {
    await _clearStaging();
    OpenedBackupZip? zip;
    try {
      onProgress?.call('Opening the backup file...');
      zip = await BackupZipReader.open(zipPath);
      final drill = _drill(zip);

      onProgress?.call('Saving a safety copy of your current data...');
      if (await DbSnapshotService.snapshotNow() == null) {
        return BackupImportResult.failed(
          'Could not save a safety copy of your current data first, so nothing '
          'was changed.',
        );
      }

      // Everything is checked in staging BEFORE any live file or row changes.
      final staging = await _stagingDir();
      final staged = await zip.stage(staging, onProgress: onProgress);

      // Only additive placement before the swap: if the swap fails, nothing the
      // app was using has changed.
      final plan = await MediaPlacer.placeAdditive(
        staged,
        imagesDir: await ImageStorageService.imagesDirectory(),
        audioDir: await AudioBackupRecorder.backupsDirectory(),
        onProgress: onProgress,
      );

      onProgress?.call('Restoring data...');
      // The zip carries its own photos and recordings, so there is nothing for
      // the Drive media download to fetch afterwards.
      await BackupService.restoreBackup(zip.dataJson, hydrateMedia: false);

      // The data now matches the zip; a different local file that had one of
      // its names is set aside (never deleted) and the zip's file takes over.
      final placement = plan.done.plus(await MediaPlacer.placeClashes(plan));

      final restoredOrders =
          await RepositoryFactory.createOrderRepository().getAllOrders();
      await ImageStorageService.verifyReferencedImages(restoredOrders);

      AppLogger.info(
        'BackupImport: done. ${placement.placed} files placed, '
        '${placement.identicalSkipped} already present, '
        '${placement.oldCopiesKept} different old copies kept.',
      );
      return BackupImportResult.success({
        ..._describe(zip, drill),
        'filesPlaced': placement.placed,
        'filesAlreadyPresent': placement.identicalSkipped,
        'oldCopiesKept': placement.oldCopiesKept,
      });
    } on BackupZipException catch (e) {
      AppLogger.warning('BackupImport: refused: ${e.message}');
      return BackupImportResult.failed(e.message);
    } on FileSystemException catch (e) {
      AppLogger.error('BackupImport: file error; data unchanged', e);
      final full = e.osError?.errorCode == 28; // ENOSPC
      return BackupImportResult.failed(full
          ? 'There is not enough free space on this device to import the backup. Nothing was changed.'
          : 'Import failed while writing files: ${e.message}. Your data was not changed.');
    } catch (e) {
      // The data swap is one transaction, so nothing is half-applied.
      AppLogger.error('BackupImport: import failed; data unchanged', e);
      return BackupImportResult.failed('Import failed: $e');
    } finally {
      await zip?.close();
      await _clearStaging();
    }
  }
}
