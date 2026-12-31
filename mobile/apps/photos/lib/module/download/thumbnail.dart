import 'dart:io';
import "dart:typed_data";

import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart'
    show isFileSystemPathMissing;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';

final _logger = Logger("ThumbnailUtil");
Future<Uint8List?> getThumbnail(EnteFile file) {
  return getThumbnailFromLocal(file, size: thumbnailLargeSize);
}

void preloadThumbnail(EnteFile file) {
  getThumbnailFromLocal(file).ignore();
}

Future<File?> getThumbnailFile(EnteFile file) async {
  final cachedThumbnail = cachedThumbnailPath(file);
  if (await cachedThumbnail.exists()) return cachedThumbnail;
  final thumbnail = await getThumbnail(file);
  if (thumbnail == null) return null;
  if (!await cachedThumbnail.exists() &&
      !await _writeCachedThumbnail(cachedThumbnail, thumbnail)) {
    return null;
  }
  return cachedThumbnail;
}

Future<Uint8List?> getThumbnailFromLocal(
  EnteFile file, {
  int size = thumbnailSmallSize,
  int quality = thumbnailQuality,
}) async {
  final lruCachedThumbnail = ThumbnailInMemoryLruCache.get(file, size);
  if (lruCachedThumbnail != null) {
    return lruCachedThumbnail;
  }
  final generation = ThumbnailInMemoryLruCache.generation;
  final key = file.cacheKey();
  final Uint8List? data;
  final id = file.localID;
  final dimensions = ThumbnailSize.square(size);
  if (id == null) {
    return null;
  } else if (defaultTargetPlatform == TargetPlatform.android && !file.isTrash) {
    // photo_manager only keys Glide by URI and second-precision modification time.
    if (file.mediaRevision case final revision?) {
      data = await LocalMediaClient.instance.thumbnail(
        id,
        revision: revision,
        cacheKey: key,
        video: file.isVideo,
        size: size,
        quality: quality,
      );
    } else {
      try {
        data = await PhotoManager.plugin.getThumbnail(
          id: id,
          option: ThumbnailOption(size: dimensions, quality: quality),
        );
      } on PlatformException catch (error) {
        if (error.code == '201' &&
            !await PhotoManager.plugin.assetExistsWithId(id)) {
          return null;
        }
        rethrow;
      }
    }
  } else {
    final asset = await file.getAsset;
    if (asset == null || !(file.isTrash || await asset.exists)) {
      return null;
    }
    data = await asset.thumbnailDataWithSize(dimensions, quality: quality);
  }
  if (generation != ThumbnailInMemoryLruCache.generation ||
      key != file.cacheKey()) {
    return null;
  }
  if (data != null) ThumbnailInMemoryLruCache.put(file, data, size);
  return data;
}

Future<bool> _writeCachedThumbnail(File cachedThumbnail, Uint8List data) async {
  try {
    await cachedThumbnail.writeAsBytes(data, flush: true);
    return true;
  } on FileSystemException catch (e) {
    if (!isFileSystemPathMissing(e)) {
      rethrow;
    }
    _logger.info(
      "Thumbnail cache directory missing during write; recreating: "
      "${cachedThumbnail.parent.path}",
    );
    await cachedThumbnail.parent.create(recursive: true);
    try {
      await cachedThumbnail.writeAsBytes(data, flush: true);
      return true;
    } on FileSystemException catch (retryError) {
      if (isFileSystemPathMissing(retryError)) {
        _logger.info(
          "Thumbnail cache path still missing after recreate; skipping write: "
          "${cachedThumbnail.path}",
        );
        return false;
      }
      rethrow;
    }
  }
}

File cachedThumbnailPath(EnteFile file) {
  final thumbnailCacheDirectory = Configuration.instance
      .getThumbnailCacheDirectory();
  return File(
    "$thumbnailCacheDirectory/${Uri.encodeComponent(file.cacheKey())}",
  );
}

File cachedFaceCropPath(String faceID, bool useTempCache) {
  late final String thumbnailCacheDirectory;
  if (useTempCache) {
    thumbnailCacheDirectory = Configuration.instance
        .getThumbnailCacheDirectory();
  } else {
    thumbnailCacheDirectory = Configuration.instance
        .getPersonFaceThumbnailCacheDirectory();
  }
  return File(thumbnailCacheDirectory + "/" + faceID);
}
