import 'dart:io';

import 'package:logging/logging.dart';
import 'package:motionphoto/motionphoto.dart';
import 'package:path/path.dart';
import 'package:photos/core/cache/image_cache.dart';
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';

final _logger = Logger("FileUtil");

void preloadFile(EnteFile file) {
  if (file.fileType == FileType.video) {
    return;
  }
  getFile(file);
}

// Delete temporary PhotoManager originals after use on iOS.
// https://github.com/CaiJingLong/flutter_photo_manager#cache-problem-of-ios
Future<File?> getFile(
  EnteFile file, {
  bool liveVideo = false,
  bool isOrigin = false,
}) async {
  if (file.localID == null) return null;
  try {
    final key = liveVideo ? '${file.cacheKey()}-video' : file.cacheKey();
    // An external rename can leave a different photo at the cached path.
    final cachedFile = isOrigin ? null : FileLruCache.get(key);
    if (cachedFile != null) return cachedFile;
    final diskFile = await _getLocalDiskFile(
      file,
      liveVideo: liveVideo,
      isOrigin: isOrigin,
    );
    if (!isOrigin && diskFile != null) {
      FileLruCache.put(key, diskFile);
    }
    return diskFile;
  } catch (e, s) {
    _logger.warning("Failed to get file", e, s);
    return null;
  }
}

Future<bool> doesLocalFileExist(EnteFile file) async {
  return await _getLocalDiskFile(file) != null;
}

Future<File?> _getLocalDiskFile(
  EnteFile file, {
  bool liveVideo = false,
  bool isOrigin = false,
}) async {
  // Return null because reading a device trash file by its file system path
  // fails with a permission-denied error.
  if (file.isTrash) {
    return null;
  }

  if (file.fileType == FileType.livePhoto && liveVideo) {
    return await Motionphoto.getLivePhotoFile(file.localID!);
  }

  final asset = await file.getAsset;
  if (asset == null || !(await asset.exists)) {
    return null;
  }
  return isOrigin ? await asset.originFile : await asset.file;
}

String getExtension(String nameOrPath) {
  var fileExtension = "unknown";
  try {
    fileExtension = extension(nameOrPath).substring(1).toLowerCase();
  } catch (e) {
    _logger.severe("Could not capture file extension");
  }
  return fileExtension;
}
