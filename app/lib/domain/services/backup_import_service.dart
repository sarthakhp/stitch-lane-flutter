import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../../backend/backend.dart';
import '../../constants/app_constants.dart';
import '../../utils/app_logger.dart';
import 'audio_backup_recorder.dart';
import 'backup_service.dart';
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

/// Holds pre-validated zip contents ready to be imported.
/// This is extracted and validated BEFORE any existing data is touched.
class _ValidatedZipContents {
  final String backupJson;
  final Map<String, dynamic> metadata;
  final Map<String, List<int>> imageFiles; // filename -> bytes
  final Map<String, List<int>> audioFiles; // filename -> bytes

  _ValidatedZipContents({
    required this.backupJson,
    required this.metadata,
    required this.imageFiles,
    required this.audioFiles,
  });
}

class BackupImportService {

  /// Rewrites a media path stored on the (possibly different) source device to
  /// this device's [dir], keyed by file name — so images and audio restore
  /// correctly regardless of the original install's absolute paths.
  static String localMediaPath(String dir, String storedPath) =>
      '$dir/${storedPath.split('/').last}';

  /// Step 1: Pick a zip file. Returns null if user cancels.
  static Future<String?> pickZipFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    return result?.files.single.path;
  }

  /// Step 2: Validate the zip and extract metadata (without touching any app data).
  /// Returns metadata for the confirmation dialog.
  static Future<BackupImportResult> validateZip(String zipPath) async {
    try {
      final contents = await _extractAndValidate(zipPath);
      return BackupImportResult.success(contents.metadata);
    } catch (e) {
      return BackupImportResult.failed(e.toString());
    }
  }

  /// Step 3: Perform the actual import, after the user confirmed.
  ///
  /// Order is chosen so a failure at any point loses nothing: the zip is fully
  /// validated first, a safety snapshot of the current data is taken, photos
  /// and recordings are written (only adds files), and finally the data is
  /// replaced in ONE database transaction (the same path as a Drive restore),
  /// so it either fully replaces the data or leaves it exactly as it was.
  static Future<BackupImportResult> importFromZip(
    String zipPath, {
    void Function(String status)? onProgress,
  }) async {
    onProgress?.call('Validating backup file...');
    final _ValidatedZipContents contents;
    try {
      contents = await _extractAndValidate(zipPath);
    } catch (e) {
      return BackupImportResult.failed('Invalid backup file: $e');
    }

    onProgress?.call('Saving a safety copy of your current data...');
    final snapshot = await DbSnapshotService.snapshotNow();
    if (snapshot == null) {
      return BackupImportResult.failed(
        'Could not save a safety copy of your current data first, so nothing '
        'was changed.',
      );
    }

    try {
      await _writeMedia(contents, onProgress);

      onProgress?.call('Restoring data...');
      // The zip carries its own photos and recordings, so there is nothing for
      // the Drive media download to fetch afterwards.
      await BackupService.restoreBackup(contents.backupJson, hydrateMedia: false);

      // Log any images the orders reference but the zip did not contain.
      // Import never deletes local image files.
      final restoredOrders =
          await RepositoryFactory.createOrderRepository().getAllOrders();
      await ImageStorageService.verifyReferencedImages(restoredOrders);

      AppLogger.info('BackupImport: Import completed successfully');
      return BackupImportResult.success(contents.metadata);
    } catch (e) {
      // The database change is atomic, so nothing was half-applied.
      AppLogger.error('BackupImport: Import failed; data unchanged', e);
      return BackupImportResult.failed('Import failed: $e');
    }
  }

  /// Writes the zip's photos and recordings into the folders the restored
  /// records will point at. Only adds files, so it is safe to do before the
  /// data is replaced.
  static Future<void> _writeMedia(
    _ValidatedZipContents contents,
    void Function(String status)? onProgress,
  ) async {
    if (contents.imageFiles.isNotEmpty) {
      onProgress?.call('Restoring ${contents.imageFiles.length} images...');
      final appDir = await getApplicationDocumentsDirectory();
      final imagesDir =
          Directory('${appDir.path}/${AppConstants.imagesFolderName}');
      if (!await imagesDir.exists()) await imagesDir.create(recursive: true);
      for (final entry in contents.imageFiles.entries) {
        await File('${imagesDir.path}/${entry.key}').writeAsBytes(entry.value);
      }
    }
    if (contents.audioFiles.isNotEmpty) {
      onProgress?.call('Restoring ${contents.audioFiles.length} audio files...');
      final audioDir = (await AudioBackupRecorder.backupsDirectory()).path;
      for (final entry in contents.audioFiles.entries) {
        await File('$audioDir/${entry.key}').writeAsBytes(entry.value);
      }
    }
  }

  /// Extracts zip and validates contents WITHOUT touching any app data.
  static Future<_ValidatedZipContents> _extractAndValidate(String zipPath) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      throw Exception('File not found: $zipPath');
    }

    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    // Find backup JSON
    final jsonFile = archive.files.where(
      (f) => f.name == AppConstants.backupFileName || f.name.endsWith('/${AppConstants.backupFileName}'),
    ).firstOrNull;

    if (jsonFile == null) {
      throw Exception('No ${AppConstants.backupFileName} found in zip');
    }

    final backupJson = utf8.decode(jsonFile.content as List<int>);

    // Validate JSON structure
    final backupData = jsonDecode(backupJson) as Map<String, dynamic>;
    if (!backupData.containsKey('version')) {
      throw Exception('Invalid backup: missing version');
    }
    if (!backupData.containsKey('boxes')) {
      throw Exception('Invalid backup: missing data');
    }
    final version = backupData['version'] as String;
    if (version != '1.0.0') {
      throw Exception('Incompatible backup version: $version');
    }

    // Extract metadata
    final metadata = backupData['metadata'] as Map<String, dynamic>? ?? {};
    final enrichedMetadata = {
      'version': backupData['version'],
      'timestamp': backupData['timestamp'],
      'customerCount': metadata['customerCount'] ?? 0,
      'orderCount': metadata['orderCount'] ?? 0,
      'measurementCount': metadata['measurementCount'] ?? 0,
    };

    // Log all files in archive for debugging
    AppLogger.info(
      'BackupImport: Zip contains ${archive.files.length} entries: '
      '${archive.files.map((f) => '${f.name} (isFile=${f.isFile}, size=${f.size})').join(', ')}',
    );

    // Extract image files (handle wrapper folder: images/x.jpg or folder/images/x.jpg)
    final Map<String, List<int>> imageFiles = {};
    for (final archiveFile in archive.files) {
      if (!archiveFile.isFile) continue;
      final imagesIdx = archiveFile.name.indexOf('images/');
      if (imagesIdx != -1) {
        final fileName = archiveFile.name.substring(imagesIdx + 'images/'.length);
        if (fileName.isNotEmpty && !fileName.startsWith('.')) {
          imageFiles[fileName] = archiveFile.content as List<int>;
        }
      }
    }
    enrichedMetadata['imageCount'] = imageFiles.length;

    // Extract audio files (handle wrapper folder: audios/x.m4a or folder/audios/x.m4a)
    final Map<String, List<int>> audioFiles = {};
    for (final archiveFile in archive.files) {
      if (!archiveFile.isFile) continue;
      final audiosIdx = archiveFile.name.indexOf('audios/');
      if (audiosIdx != -1) {
        final fileName = archiveFile.name.substring(audiosIdx + 'audios/'.length);
        if (fileName.isNotEmpty && !fileName.startsWith('.')) {
          audioFiles[fileName] = archiveFile.content as List<int>;
        }
      }
    }
    enrichedMetadata['audioCount'] = audioFiles.length;

    AppLogger.info(
      'BackupImport: Validated zip - ${enrichedMetadata['customerCount']} customers, '
      '${enrichedMetadata['orderCount']} orders, ${enrichedMetadata['measurementCount']} measurements, '
      '${imageFiles.length} images, ${audioFiles.length} audio files',
    );

    return _ValidatedZipContents(
      backupJson: backupJson,
      metadata: enrichedMetadata,
      imageFiles: imageFiles,
      audioFiles: audioFiles,
    );
  }
}
