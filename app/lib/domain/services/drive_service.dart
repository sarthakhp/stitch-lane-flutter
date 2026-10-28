import 'dart:convert';
import 'package:googleapis/drive/v3.dart' as drive;
import 'drive_auth_service.dart';
import 'backup_guard.dart';
import 'backup_safety/backup_retention.dart';
import '../../utils/app_logger.dart';
import '../../constants/app_constants.dart';

class DriveService {
  static const String appFolderName = AppConstants.appName;
  static const String backupFileName = 'stitch_genie_backup.json';
  static const String _legacyBackupFileName = 'stitch_lane_backup.json';

  /// The backup as it was before the most recent upload. If a bad upload ever
  /// replaces the main file, this is the way back.
  static const String previousBackupFileName = 'stitch_genie_backup_prev.json';
  static const String imagesFolderName = 'images';
  static const String audiosFolderName = 'audios';

  /// Whether Google Drive is usable right now. All Drive-auth logic lives in
  /// [DriveAuthService], kept separate from the app session — see that class.
  static Future<bool> isSignedIn() => DriveAuthService.isConnected();

  /// Authenticated Drive client. Delegates to [DriveAuthService], which throws
  /// [DriveAuthException] when an interactive reconnect is required.
  static Future<drive.DriveApi> getDriveApi() => DriveAuthService.getDriveApi();

  static Future<String?> _getAppDataFolderId(drive.DriveApi driveApi) async {
    return 'appDataFolder';
  }

  static Future<String?> _findBackupFile(
    drive.DriveApi driveApi,
    String folderId, {
    List<String>? names,
  }) async {
    for (final fileName in names ?? [backupFileName, _legacyBackupFileName]) {
      final fileList = await driveApi.files.list(
        q: "name='$fileName' and '$folderId' in parents and trashed=false",
        spaces: 'appDataFolder',
        $fields: 'files(id, name)',
      );

      if (fileList.files != null && fileList.files!.isNotEmpty) {
        if (fileName == _legacyBackupFileName) {
          AppLogger.info('Found legacy backup file, will migrate to new name on next backup');
        }
        return fileList.files!.first.id;
      }
    }

    return null;
  }

  /// Throws if Drive stored a different number of bytes than we sent, so a
  /// truncated upload is reported as a failed backup instead of a silent one.
  static void _verifyUploadedSize(drive.File file, int expectedBytes) {
    final stored = int.tryParse(file.size ?? '');
    if (stored != null && stored != expectedBytes) {
      throw Exception(
        'Backup verification failed: uploaded $expectedBytes bytes, Drive stored $stored',
      );
    }
  }

  /// Best effort: copy the current backup aside before it is overwritten. A
  /// failure here must never block the backup itself.
  static Future<void> _keepPreviousCopy(
    drive.DriveApi driveApi,
    String folderId,
    String currentFileId,
  ) async {
    try {
      final old = await driveApi.files.list(
        q: "name='$previousBackupFileName' and '$folderId' in parents and trashed=false",
        spaces: 'appDataFolder',
        $fields: 'files(id)',
      );
      for (final f in old.files ?? const <drive.File>[]) {
        if (f.id != null) await driveApi.files.delete(f.id!);
      }
      await driveApi.files.copy(
        drive.File()
          ..name = previousBackupFileName
          ..parents = [folderId],
        currentFileId,
      );
    } catch (e) {
      AppLogger.warning('Could not keep previous backup copy: $e');
    }
  }

  /// Best effort, after a good upload: keep today's copy of the backup under a
  /// dated name (replacing an earlier one from the same day) and prune older
  /// copies per [BackupRetention]. A failure here must never fail the backup.
  static Future<void> _keepDatedCopy(
    drive.DriveApi driveApi,
    String folderId,
    String currentFileId,
  ) async {
    try {
      final now = DateTime.now();
      final todayName = BackupRetention.fileNameFor(now);
      final existing = await _listDatedFiles(driveApi, folderId);

      for (final f in existing.where((f) => f.name == todayName)) {
        await driveApi.files.delete(f.id);
      }
      await driveApi.files.copy(
        drive.File()
          ..name = todayName
          ..parents = [folderId],
        currentFileId,
      );

      final names = [...existing.map((f) => f.name), todayName];
      final doomed = BackupRetention.toDelete(names, now).toSet();
      for (final f in existing.where((f) => doomed.contains(f.name))) {
        await driveApi.files.delete(f.id);
      }
    } catch (e) {
      AppLogger.warning('Could not keep a dated backup copy: $e');
    }
  }

  static Future<List<({String id, String name})>> _listDatedFiles(
    drive.DriveApi driveApi,
    String folderId,
  ) async {
    final out = <({String id, String name})>[];
    String? pageToken;
    do {
      final page = await driveApi.files.list(
        q: "name contains '${BackupRetention.filePrefix}' and '$folderId' in parents and trashed=false",
        spaces: 'appDataFolder',
        $fields: 'nextPageToken, files(id, name)',
        pageSize: 100,
        pageToken: pageToken,
      );
      for (final f in page.files ?? const <drive.File>[]) {
        if (f.id != null &&
            f.name != null &&
            BackupRetention.dateOf(f.name!) != null) {
          out.add((id: f.id!, name: f.name!));
        }
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  /// Dated copies available to restore, newest first.
  static Future<List<({String name, DateTime date})>> listDatedBackups() async {
    final driveApi = await getDriveApi();
    final folderId = await _getAppDataFolderId(driveApi);
    if (folderId == null) return const [];
    final files = await _listDatedFiles(driveApi, folderId);
    return [
      for (final f in files) (name: f.name, date: BackupRetention.dateOf(f.name)!),
    ]..sort((a, b) => b.date.compareTo(a.date));
  }

  static const String _itemCountProp = 'itemCount';

  /// Item count stored on the existing Drive file at its last upload, or null
  /// if unknown (older upload / read failure). Unknown never blocks a backup.
  static Future<int?> _storedItemCount(drive.DriveApi driveApi, String fileId) async {
    try {
      final file = await driveApi.files.get(fileId, $fields: 'appProperties')
          as drive.File;
      return int.tryParse(file.appProperties?[_itemCountProp] ?? '');
    } catch (e) {
      AppLogger.warning('Could not read stored backup size: $e');
      return null;
    }
  }

  /// [allowShrink] is passed only after the user explicitly confirmed that
  /// replacing a much bigger backup with a much smaller one is intended.
  static Future<void> uploadBackup(String jsonData, {bool allowShrink = false}) async {
    // Last line of defense: never overwrite the cloud backup with an empty
    // dataset (0 customers AND 0 orders), e.g. a backup firing right after a
    // fresh sign-in before any data exists. The runners check this up front for
    // good UX; this guard catches any caller — including future ones — that
    // reaches the actual irreversible overwrite. See [BackupGuard].
    if (BackupGuard.isEmptyBackupJson(jsonData)) {
      AppLogger.warning(
        'Refusing to upload an empty backup (0 customers, 0 orders) — '
        'existing Drive backup left untouched.',
      );
      throw const EmptyBackupException();
    }

    AppLogger.info('Starting backup upload...');
    final driveApi = await getDriveApi();
    final folderId = await _getAppDataFolderId(driveApi);

    if (folderId == null) {
      throw Exception('Failed to access app data folder');
    }

    AppLogger.info('Checking for existing backup file...');
    final existingFileId = await _findBackupFile(driveApi, folderId);

    final newItems = BackupGuard.itemCountFromJson(jsonData);
    if (existingFileId != null && newItems != null && !allowShrink) {
      final previousItems = await _storedItemCount(driveApi, existingFileId);
      if (previousItems != null &&
          BackupShrinkGuard.isSuspiciousShrink(
            previousItems: previousItems,
            newItems: newItems,
          )) {
        AppLogger.warning(
          'Refusing shrinking backup: $previousItems -> $newItems items.',
        );
        throw SuspiciousShrinkException(previousItems, newItems);
      }
    }
    final itemProps = newItems == null
        ? null
        : {_itemCountProp: newItems.toString()};

    final bytes = utf8.encode(jsonData);
    final media = drive.Media(
      Stream.value(bytes),
      bytes.length,
    );

    if (existingFileId != null) {
      await _keepPreviousCopy(driveApi, folderId, existingFileId);
      AppLogger.info('Updating existing backup file...');
      final updated = await driveApi.files.update(
        drive.File()..appProperties = itemProps,
        existingFileId,
        uploadMedia: media,
        $fields: 'id,size',
      );
      _verifyUploadedSize(updated, bytes.length);
      AppLogger.info('Backup file updated successfully');
      await _keepDatedCopy(driveApi, folderId, existingFileId);
    } else {
      AppLogger.info('Creating new backup file...');
      final file = drive.File()
        ..name = backupFileName
        ..parents = [folderId]
        ..appProperties = itemProps;

      final created = await driveApi.files.create(
        file,
        uploadMedia: media,
        $fields: 'id,size',
      );
      _verifyUploadedSize(created, bytes.length);
      AppLogger.info('Backup file created successfully');
      if (created.id != null) await _keepDatedCopy(driveApi, folderId, created.id!);
    }
  }

  static Future<String?> downloadBackup() async =>
      (await downloadBackupWithTime())?.json;

  /// Downloads the backup plus Drive's `modifiedTime` for it. The backup is
  /// one file updated in place on every backup, so `modifiedTime` is when
  /// the user last actually backed up. The `lastBackupTime` inside the JSON
  /// is not: it is snapshotted before that backup's own success is recorded.
  /// [previous] fetches the copy kept before the latest upload (see
  /// [previousBackupFileName]) instead of the latest backup.
  /// [fileName] fetches one dated copy (see [listDatedBackups]).
  static Future<({String json, DateTime? modifiedTime})?> downloadBackupWithTime({
    bool previous = false,
    String? fileName,
  }) async {
    final driveApi = await getDriveApi();
    final folderId = await _getAppDataFolderId(driveApi);

    if (folderId == null) {
      throw Exception('Failed to access app data folder');
    }

    final fileId = await _findBackupFile(
      driveApi,
      folderId,
      names: fileName != null
          ? [fileName]
          : (previous ? [previousBackupFileName] : null),
    );

    if (fileId == null) {
      return null;
    }

    DateTime? modifiedTime;
    try {
      final meta = await driveApi.files.get(fileId, $fields: 'modifiedTime') as drive.File;
      modifiedTime = meta.modifiedTime?.toLocal();
    } catch (e) {
      AppLogger.warning('downloadBackup: could not read modifiedTime: $e');
    }

    final response = await driveApi.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final dataBytes = <int>[];
    await for (var chunk in response.stream) {
      dataBytes.addAll(chunk);
    }

    return (json: utf8.decode(dataBytes), modifiedTime: modifiedTime);
  }

  static Future<BackupInfo?> getBackupInfo() async {
    try {
      final driveApi = await getDriveApi();
      final folderId = await _getAppDataFolderId(driveApi);

      if (folderId == null) {
        return null;
      }

      drive.File? file;
      for (final fileName in [backupFileName, _legacyBackupFileName]) {
        final fileList = await driveApi.files.list(
          q: "name='$fileName' and '$folderId' in parents and trashed=false",
          spaces: 'appDataFolder',
          $fields: 'files(id, name, size, modifiedTime)',
        );
        if (fileList.files != null && fileList.files!.isNotEmpty) {
          file = fileList.files!.first;
          break;
        }
      }

      if (file == null) {
        return null;
      }
      final backupSize = int.tryParse(file.size ?? '0') ?? 0;

      final images = await DriveServiceImageOperations.listImagesInFolder(driveApi);
      final imagesSize = images.fold<int>(
        0,
        (sum, img) => sum + (int.tryParse(img['size']?.toString() ?? '0') ?? 0),
      );

      final audios = await DriveServiceAudioOperations.listAudiosInFolder(driveApi);
      final audiosSize = audios.fold<int>(
        0,
        (sum, audio) => sum + (int.tryParse(audio['size']?.toString() ?? '0') ?? 0),
      );

      return BackupInfo(
        lastModified: file.modifiedTime ?? DateTime.now(),
        size: backupSize + imagesSize + audiosSize,
      );
    } catch (e) {
      return null;
    }
  }
}

class BackupInfo {
  final DateTime lastModified;
  final int size;

  BackupInfo({
    required this.lastModified,
    required this.size,
  });

  String get formattedSize {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

extension DriveServiceImageOperations on DriveService {
  static Future<String?> _getImagesFolderId(drive.DriveApi driveApi) async {
    final folderId = await DriveService._getAppDataFolderId(driveApi);
    if (folderId == null) return null;

    final fileList = await driveApi.files.list(
      q: "name='${DriveService.imagesFolderName}' and '$folderId' in parents and mimeType='application/vnd.google-apps.folder' and trashed=false",
      spaces: 'appDataFolder',
      $fields: 'files(id, name)',
    );

    if (fileList.files != null && fileList.files!.isNotEmpty) {
      return fileList.files!.first.id;
    }

    final folderMetadata = drive.File()
      ..name = DriveService.imagesFolderName
      ..mimeType = 'application/vnd.google-apps.folder'
      ..parents = [folderId];

    final folder = await driveApi.files.create(
      folderMetadata,
      $fields: 'id',
    );

    AppLogger.info('Created images folder: ${folder.id}');
    return folder.id;
  }

  static Future<List<Map<String, dynamic>>> listImagesInFolder(drive.DriveApi driveApi) async {
    final imagesFolderId = await _getImagesFolderId(driveApi);
    if (imagesFolderId == null) return [];

    final results = <Map<String, dynamic>>[];
    String? pageToken;

    do {
      final fileList = await driveApi.files.list(
        q: "'$imagesFolderId' in parents and trashed=false",
        spaces: 'appDataFolder',
        $fields: 'nextPageToken, files(id, name, size, modifiedTime)',
        pageSize: 1000,
        pageToken: pageToken,
      );

      if (fileList.files != null) {
        results.addAll(fileList.files!.map((file) => {
          'id': file.id,
          'name': file.name,
          'size': file.size,
          'modifiedTime': file.modifiedTime,
        }));
      }

      pageToken = fileList.nextPageToken;
    } while (pageToken != null);

    return results;
  }

  static Future<void> uploadImage(drive.DriveApi driveApi, String fileName, List<int> imageBytes) async {
    final imagesFolderId = await _getImagesFolderId(driveApi);
    if (imagesFolderId == null) {
      throw Exception('Failed to access images folder');
    }

    final fileList = await driveApi.files.list(
      q: "name='$fileName' and '$imagesFolderId' in parents and trashed=false",
      spaces: 'appDataFolder',
      $fields: 'files(id)',
    );

    final media = drive.Media(
      Stream.value(imageBytes),
      imageBytes.length,
    );

    if (fileList.files != null && fileList.files!.isNotEmpty) {
      await driveApi.files.update(
        drive.File(),
        fileList.files!.first.id!,
        uploadMedia: media,
      );
      AppLogger.info('Updated existing image: $fileName');
    } else {
      final fileMetadata = drive.File()
        ..name = fileName
        ..parents = [imagesFolderId];

      await driveApi.files.create(
        fileMetadata,
        uploadMedia: media,
      );
      AppLogger.info('Uploaded new image: $fileName');
    }
  }

  static Future<List<int>?> downloadImage(drive.DriveApi driveApi, String fileId) async {
    try {
      final media = await driveApi.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;

      final List<int> dataStore = [];
      await for (var data in media.stream) {
        dataStore.addAll(data);
      }

      return dataStore;
    } catch (e) {
      AppLogger.error('Failed to download image', e);
      return null;
    }
  }

  static Future<void> deleteImageFromDrive(drive.DriveApi driveApi, String fileId) async {
    try {
      await driveApi.files.delete(fileId);
      AppLogger.info('Deleted image from Drive: $fileId');
    } catch (e) {
      AppLogger.error('Failed to delete image from Drive', e);
      rethrow;
    }
  }
}

extension DriveServiceAudioOperations on DriveService {
  static Future<String?> _getAudiosFolderId(drive.DriveApi driveApi) async {
    final folderId = await DriveService._getAppDataFolderId(driveApi);
    if (folderId == null) return null;

    final fileList = await driveApi.files.list(
      q: "name='${DriveService.audiosFolderName}' and '$folderId' in parents and mimeType='application/vnd.google-apps.folder' and trashed=false",
      spaces: 'appDataFolder',
      $fields: 'files(id, name)',
    );

    if (fileList.files != null && fileList.files!.isNotEmpty) {
      return fileList.files!.first.id;
    }

    final folderMetadata = drive.File()
      ..name = DriveService.audiosFolderName
      ..mimeType = 'application/vnd.google-apps.folder'
      ..parents = [folderId];

    final folder = await driveApi.files.create(
      folderMetadata,
      $fields: 'id',
    );

    AppLogger.info('Created audios folder: ${folder.id}');
    return folder.id;
  }

  static Future<List<Map<String, dynamic>>> listAudiosInFolder(drive.DriveApi driveApi) async {
    final audiosFolderId = await _getAudiosFolderId(driveApi);
    if (audiosFolderId == null) return [];

    final results = <Map<String, dynamic>>[];
    String? pageToken;

    do {
      final fileList = await driveApi.files.list(
        q: "'$audiosFolderId' in parents and trashed=false",
        spaces: 'appDataFolder',
        $fields: 'nextPageToken, files(id, name, size, modifiedTime)',
        pageSize: 1000,
        pageToken: pageToken,
      );

      if (fileList.files != null) {
        results.addAll(fileList.files!.map((file) => {
          'id': file.id,
          'name': file.name,
          'size': file.size,
          'modifiedTime': file.modifiedTime,
        }));
      }

      pageToken = fileList.nextPageToken;
    } while (pageToken != null);

    return results;
  }

  static Future<void> uploadAudio(drive.DriveApi driveApi, String fileName, List<int> audioBytes) async {
    final audiosFolderId = await _getAudiosFolderId(driveApi);
    if (audiosFolderId == null) {
      throw Exception('Failed to access audios folder');
    }

    final fileList = await driveApi.files.list(
      q: "name='$fileName' and '$audiosFolderId' in parents and trashed=false",
      spaces: 'appDataFolder',
      $fields: 'files(id)',
    );

    final media = drive.Media(
      Stream.value(audioBytes),
      audioBytes.length,
    );

    if (fileList.files != null && fileList.files!.isNotEmpty) {
      await driveApi.files.update(
        drive.File(),
        fileList.files!.first.id!,
        uploadMedia: media,
      );
      AppLogger.info('Updated existing audio: $fileName');
    } else {
      final fileMetadata = drive.File()
        ..name = fileName
        ..parents = [audiosFolderId];

      await driveApi.files.create(
        fileMetadata,
        uploadMedia: media,
      );
      AppLogger.info('Uploaded new audio: $fileName');
    }
  }

  static Future<List<int>?> downloadAudio(drive.DriveApi driveApi, String fileId) async {
    try {
      final media = await driveApi.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;

      final List<int> dataStore = [];
      await for (var data in media.stream) {
        dataStore.addAll(data);
      }

      return dataStore;
    } catch (e) {
      AppLogger.error('Failed to download audio', e);
      return null;
    }
  }

  static Future<void> deleteAudioFromDrive(drive.DriveApi driveApi, String fileId) async {
    try {
      await driveApi.files.delete(fileId);
      AppLogger.info('Deleted audio from Drive: $fileId');
    } catch (e) {
      AppLogger.error('Failed to delete audio from Drive', e);
      rethrow;
    }
  }
}
