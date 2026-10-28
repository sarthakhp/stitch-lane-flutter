import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../backend/backend.dart';
import '../../constants/app_constants.dart';
import '../../utils/app_logger.dart';
import 'audio_backup_recorder.dart';
import 'backup_safety/backup_drill.dart';
import 'backup_service.dart';
import 'backup_zip/backup_zip_reader.dart';
import 'backup_zip/backup_zip_writer.dart';
import 'backup_zip/zip_entry_policy.dart';
import 'drive_service.dart';
import 'image_storage_service.dart';

class ZipExportResult {
  final int images;
  final int audios;
  final int bytes;

  /// True when the file went to the share sheet (large backups) rather than
  /// the save dialog.
  final bool shared;

  const ZipExportResult({
    required this.images,
    required this.audios,
    required this.bytes,
    required this.shared,
  });

  String get sizeLabel => bytes >= 1024 * 1024
      ? '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB'
      : '${(bytes / 1024).toStringAsFixed(0)} KB';

  /// One line for the user, after the export has been checked.
  String get summary => '${shared ? 'Backup zip is ready to save' : 'Backup zip saved'} '
      'and checked: $images photos, $audios recordings ($sizeLabel).';
}

/// Exports everything on the phone (or on Drive) as one zip. See
/// BACKUP_ZIP_DESIGN.md: the zip is built on disk one file at a time, checked
/// by reading it back, and only then handed to the user.
class BackupExportService {
  BackupExportService._();

  /// The system "save as" dialog needs the whole file in memory on Android, so
  /// bigger zips go through the share sheet, which streams from disk.
  static const saveDialogMaxBytes = 100 * 1024 * 1024;

  static Future<Directory> _exportsDir() async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/backup_exports');
    await dir.create(recursive: true);
    return dir;
  }

  /// Old exports (kept so a share target can finish reading) are removed.
  static Future<void> _cleanOldExports(Directory dir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 1));
      await for (final e in dir.list()) {
        if (e is File && (await e.lastModified()).isBefore(cutoff)) await e.delete();
        if (e is Directory) await e.delete(recursive: true);
      }
    } catch (e) {
      AppLogger.warning('BackupExport: could not clean old exports: $e');
    }
  }

  static String _stamp() =>
      DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;

  static Future<String> _appVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return 'unknown';
    }
  }

  // ── what goes in ──────────────────────────────────────────────────────────

  /// Every file in the photo folder, de-duplicated by name.
  static Future<Map<String, File>> _collectImages() async {
    final out = <String, File>{};
    for (final path in await ImageStorageService.getAllImagePaths()) {
      final name = path.split('/').last;
      if (!ZipEntryPolicy.isSafeFileName(name)) {
        AppLogger.warning('BackupExport: skipping image with unusual name: $name');
        continue;
      }
      out.putIfAbsent(name, () => File(path));
    }
    return out;
  }

  /// Everything in the recordings folder (recordings AND their transcript
  /// files), plus any recording the data points at that lives elsewhere (older
  /// builds kept them next to the database). Measurements AND orders link
  /// recordings, so both are read.
  static Future<Map<String, File>> _collectAudio({
    required OrderRepository orderRepository,
    required MeasurementRepository measurementRepository,
  }) async {
    final out = <String, File>{};
    final dir = await AudioBackupRecorder.backupsDirectory();
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = e.path.split('/').last;
      if (ZipEntryPolicy.isSafeFileName(name)) out[name] = e;
    }

    final referenced = <String>{
      for (final m in await measurementRepository.getAllMeasurements()) ...m.audioFilePaths,
      for (final o in await orderRepository.getAllOrders()) ...o.audioFilePaths,
    };
    for (final path in referenced) {
      if (path.trim().isEmpty) continue;
      final name = path.split('/').last;
      if (out.containsKey(name) || !ZipEntryPolicy.isSafeFileName(name)) continue;
      final file = File(path);
      if (await file.exists()) {
        out[name] = file;
      } else {
        AppLogger.warning('BackupExport: referenced recording is missing: $path');
      }
    }
    return out;
  }

  // ── building and checking ─────────────────────────────────────────────────

  /// Writes the whole local backup to [outPath]. Streams file by file; memory
  /// use is one file at a time.
  static Future<ZipWriteSummary> buildLocalZip({
    required String outPath,
    required OrderRepository orderRepository,
    required MeasurementRepository measurementRepository,
    void Function(String status)? onProgress,
  }) async {
    final writer = BackupZipWriter(outPath)..open();
    try {
      onProgress?.call('Reading local data...');
      final json = await BackupService.createBackup();
      writer.addData(json);

      final images = await _collectImages();
      var n = 0;
      for (final e in images.entries) {
        onProgress?.call('Adding photo ${++n} of ${images.length}...');
        await writer.addImage(e.value, e.key);
      }

      final audios = await _collectAudio(
        orderRepository: orderRepository,
        measurementRepository: measurementRepository,
      );
      n = 0;
      for (final e in audios.entries) {
        onProgress?.call('Adding recording ${++n} of ${audios.length}...');
        await writer.addAudio(e.value, e.key);
      }

      final drill = BackupDrill.check(json, localCustomers: 0, localOrders: 0);
      return await writer.finish(
        counts: {
          'customers': drill.customers,
          'orders': drill.orders,
          'measurements': drill.measurements,
        },
        appVersion: await _appVersion(),
      );
    } catch (_) {
      await writer.abort();
      rethrow;
    }
  }

  /// Reads the finished zip back and checks it against what was meant to be
  /// written. Throws if anything is off, so a bad export is never reported as
  /// a good one.
  static Future<void> verifyZip(
    String path,
    ZipWriteSummary expected,
    Directory scratch, {
    void Function(String status)? onProgress,
  }) async {
    onProgress?.call('Checking the zip...');
    final zip = await BackupZipReader.open(path);
    try {
      final drill = BackupDrill.check(zip.dataJson, localCustomers: 0, localOrders: 0);
      if (!drill.ok) throw BackupZipException('The data in the zip is not readable: ${drill.summary}');
      if (zip.imageCount != expected.images || zip.audioCount != expected.audios) {
        throw BackupZipException(
            'The zip has ${zip.imageCount} photos and ${zip.audioCount} recordings, expected '
            '${expected.images} and ${expected.audios}.');
      }
      if (zip.manifest == null) {
        throw const BackupZipException('The zip has no checksum list.');
      }
      await zip.verifyContents(scratch);
    } finally {
      await zip.close();
    }
  }

  // ── public entry points ───────────────────────────────────────────────────

  static Future<ZipExportResult> exportLocalBackupAsZip({
    required CustomerRepository customerRepository,
    required OrderRepository orderRepository,
    required MeasurementRepository measurementRepository,
    required SettingsRepository settingsRepository,
    MeasurementFieldRepository? measurementFieldRepository,
    void Function(String status)? onProgress,
  }) async {
    final dir = await _exportsDir();
    await _cleanOldExports(dir);
    final fileName = '${AppConstants.backupZipPrefix}_local_${_stamp()}.zip';
    final partial = '${dir.path}/$fileName.partial';
    final finalPath = '${dir.path}/$fileName';
    final scratch = Directory('${dir.path}/verify_scratch');
    try {
      final summary = await buildLocalZip(
        outPath: partial,
        orderRepository: orderRepository,
        measurementRepository: measurementRepository,
        onProgress: onProgress,
      );
      await verifyZip(partial, summary, scratch, onProgress: onProgress);
      await File(partial).rename(finalPath);
      return await _deliver(finalPath, fileName, summary, onProgress);
    } catch (_) {
      await _deleteQuietly(File(partial));
      rethrow;
    } finally {
      await _deleteDirQuietly(scratch);
    }
  }

  static Future<ZipExportResult> exportDriveBackupAsZip({
    void Function(String status)? onProgress,
  }) async {
    final dir = await _exportsDir();
    await _cleanOldExports(dir);
    final fileName = '${AppConstants.backupZipPrefix}_${_stamp()}.zip';
    final partial = '${dir.path}/$fileName.partial';
    final finalPath = '${dir.path}/$fileName';
    final scratch = Directory('${dir.path}/verify_scratch');
    final writer = BackupZipWriter(partial)..open();
    try {
      onProgress?.call('Downloading backup data...');
      final json = await DriveService.downloadBackup();
      if (json == null) throw Exception('No backup found on Google Drive');
      writer.addData(json);

      final driveApi = await DriveService.getDriveApi();
      final images = await DriveServiceImageOperations.listImagesInFolder(driveApi);
      for (var i = 0; i < images.length; i++) {
        final id = images[i]['id'] as String?;
        final name = images[i]['name'] as String? ?? 'image_$i';
        if (id == null || !ZipEntryPolicy.isSafeFileName(name)) continue;
        onProgress?.call('Downloading photo ${i + 1} of ${images.length}...');
        final bytes = await DriveServiceImageOperations.downloadImage(driveApi, id);
        if (bytes != null) {
          writer.addBytes(ZipEntryKind.image, name, Uint8List.fromList(bytes));
        }
      }

      final audios = await DriveServiceAudioOperations.listAudiosInFolder(driveApi);
      for (var i = 0; i < audios.length; i++) {
        final id = audios[i]['id'] as String?;
        final name = audios[i]['name'] as String? ?? 'audio_$i.m4a';
        if (id == null || !ZipEntryPolicy.isSafeFileName(name)) continue;
        onProgress?.call('Downloading recording ${i + 1} of ${audios.length}...');
        final bytes = await DriveServiceAudioOperations.downloadAudio(driveApi, id);
        if (bytes != null) {
          writer.addBytes(ZipEntryKind.audio, name, Uint8List.fromList(bytes));
        }
      }

      final drill = BackupDrill.check(json, localCustomers: 0, localOrders: 0);
      final summary = await writer.finish(
        counts: {
          'customers': drill.customers,
          'orders': drill.orders,
          'measurements': drill.measurements,
        },
        appVersion: await _appVersion(),
      );
      await verifyZip(partial, summary, scratch, onProgress: onProgress);
      await File(partial).rename(finalPath);
      return await _deliver(finalPath, fileName, summary, onProgress);
    } catch (_) {
      await writer.abort();
      rethrow;
    } finally {
      await _deleteDirQuietly(scratch);
    }
  }

  // ── handing the file over ─────────────────────────────────────────────────

  static Future<ZipExportResult> _deliver(
    String path,
    String fileName,
    ZipWriteSummary summary,
    void Function(String status)? onProgress,
  ) async {
    final size = await File(path).length();
    onProgress?.call('Saving...');

    if (size <= saveDialogMaxBytes) {
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save Backup',
        fileName: fileName,
        bytes: await File(path).readAsBytes(),
      );
      await _deleteQuietly(File(path));
      if (savedPath == null) throw Exception('Save cancelled');
      AppLogger.info('BackupExport: saved to $savedPath ($size bytes)');
      return ZipExportResult(
          images: summary.images, audios: summary.audios, bytes: size, shared: false);
    }

    // Large: the share sheet reads the file straight from disk. The file stays
    // until the next export cleans it, because the target app reads it later.
    await SharePlus.instance.share(ShareParams(
      files: [XFile(path, mimeType: 'application/zip')],
      subject: fileName,
    ));
    AppLogger.info('BackupExport: handed to share sheet ($size bytes)');
    return ZipExportResult(
        images: summary.images, audios: summary.audios, bytes: size, shared: true);
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static Future<void> _deleteDirQuietly(Directory d) async {
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }
}
