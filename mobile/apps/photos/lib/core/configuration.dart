import "dart:io";

import 'package:backup_exclusion/backup_exclusion.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photos/core/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Configuration {
  Configuration._privateConstructor();

  static final Configuration instance = Configuration._privateConstructor();

  static const lastTempFolderClearTimeKey = "last_temp_folder_clear_time";
  static const userIDKey = "user_id";
  static final _logger = Logger("Configuration");

  late String _documentsDirectory;
  late SharedPreferences _preferences;
  late String _tempDocumentsDirPath;
  late String _thumbnailCacheDirectory;
  late String _personFaceThumbnailCacheDirectory;

  Future<void> init(SharedPreferences preferences) async {
    _preferences = preferences;
    _documentsDirectory = (await getApplicationDocumentsDirectory()).path;
    final appSupportDirectory = await getApplicationSupportDirectory();
    await excludeFromBackup(_documentsDirectory);
    await excludeFromBackup(appSupportDirectory.path);
    _tempDocumentsDirPath = _documentsDirectory + "/temp/";
    final tempDocumentsDir = Directory(_tempDocumentsDirPath);
    await _cleanUpStaleFiles(tempDocumentsDir);
    tempDocumentsDir.createSync(recursive: true);
    final tempDirectoryPath = (await getTemporaryDirectory()).path;
    _thumbnailCacheDirectory = tempDirectoryPath + "/thumbnail-cache";
    Directory(_thumbnailCacheDirectory).createSync(recursive: true);
    _personFaceThumbnailCacheDirectory =
        _documentsDirectory + "/person-face-thumbnail-cache";
    Directory(_personFaceThumbnailCacheDirectory).createSync(recursive: true);
  }

  Future<void> _cleanUpStaleFiles(Directory tempDocumentsDir) async {
    try {
      final currentTime = DateTime.now().microsecondsSinceEpoch;
      if (tempDocumentsDir.existsSync() &&
          (_preferences.getInt(lastTempFolderClearTimeKey) ?? 0) <
              (currentTime - tempDirCleanUpInterval)) {
        final files = tempDocumentsDir.listSync();
        for (final file in files) {
          if (file is File) {
            _logger.info("Deleting file: ${file.path}");
            await file.delete();
          } else if (file is Directory) {
            await file.delete(recursive: true);
          }
        }
        await _preferences.setInt(lastTempFolderClearTimeKey, currentTime);
      } else {
        _logger.info("Skipping temp folder clear");
      }
    } catch (e) {
      _logger.warning(e);
    }
  }

  // Caution: This directory is cleared on app start
  String getTempDirectory() {
    return _tempDocumentsDirPath;
  }

  String getThumbnailCacheDirectory() {
    return _thumbnailCacheDirectory;
  }

  String getPersonFaceThumbnailCacheDirectory() {
    return _personFaceThumbnailCacheDirectory;
  }
}
