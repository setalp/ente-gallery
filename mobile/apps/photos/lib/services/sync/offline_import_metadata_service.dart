import "dart:io";

import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/models/file/file.dart";
import "package:photos/models/location/location.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/exif.dart";
import "package:photos/module/metadata/local_file.dart";
import 'package:photos/module/metadata/location.dart';
import "package:photos/module/metadata/photo.dart";
import "package:photos/services/process_activity.dart";

class OfflineImportMetadataService {
  static const kProcessingVersion = 4;

  final _logger = Logger("OfflineImportMetadataService");
  final _db = FilesDB.instance;

  OfflineImportMetadataService._privateConstructor();

  static final instance = OfflineImportMetadataService._privateConstructor();

  Future<void> processPendingFiles() async {
    final batchSize = isProcessBg ? 10 : 25;
    ({int creationTime, int generatedID})? cursor;
    while (true) {
      if (isProcessBg && await isForegroundEngineActive()) {
        _logger.info("Foreground active, stopping background processing");
        return;
      }
      final files = await _db.getPendingLocalFiles(
        kProcessingVersion,
        limit: batchSize,
        cursor: cursor,
      );
      if (files.isEmpty) {
        return;
      }
      cursor = (
        creationTime: files.last.creationTime!,
        generatedID: files.last.generatedID!,
      );

      final event = await processBatch(files, _processFile);
      if (event.updatedFiles.isNotEmpty) Bus.instance.fire(event);

      if (files.length < batchSize) {
        return;
      }
    }
  }

  static Future<LocalPhotosUpdatedEvent> processBatch(
    List<EnteFile> files,
    Future<bool> Function(EnteFile) processFile,
  ) async {
    final updatedFiles = <EnteFile>[];
    final changedDateIDs = <String>{};
    var locationsChanged = false;
    for (final file in files) {
      final id = file.localID;
      if (id == null || id.isEmpty) continue;
      final previousTime = (file.creationTime, file.galleryWallClock);
      final previousLocation = file.hasLocation ? file.location : null;
      if (!await processFile(file)) continue;
      if (previousTime != (file.creationTime, file.galleryWallClock)) {
        changedDateIDs.add(id);
      }
      locationsChanged |=
          previousLocation != (file.hasLocation ? file.location : null);
      updatedFiles.add(file);
    }
    return LocalPhotosUpdatedEvent.metadata(
      updatedFiles,
      changedDateIDs: changedDateIDs,
      locationsChanged: locationsChanged,
    );
  }

  Future<bool> _processFile(EnteFile file) async {
    try {
      final originFile = await getFile(file, isOrigin: true);
      if (originFile == null || !originFile.existsSync()) {
        return false;
      }

      final fileSize = await originFile.length();
      final metadata = shouldReadExif(file)
          ? await tryReadPhotoMetadata(originFile)
          : null;
      final dimensions = metadata?.dimensions;
      if (dimensions != null) {
        applyDisplayDimensions(file, dimensions.width, dimensions.height);
      }

      await _updateLocationAndDimensions(
        file,
        originFile,
        metadata?.embeddedLocation,
      );

      final captureTime = metadata?.creationDateTime;
      applyCreationTimeMetadata(file, captureTime);
      if (metadata != null) {
        applyMediaTypeMetadata(
          file,
          metadata.isPanorama,
          metadata.motionVideoStart?.toInt(),
          dateTime: captureTime?.dateTime,
        );
      }

      final updated = await _db.updateOfflineImportMetadata(
        file.generatedID!,
        processingVersion: kProcessingVersion,
        modificationTime: file.modificationTime!,
        mediaRevision: file.mediaRevision,
        creationTime: file.creationTime,
        dateTime: file.pubMagicMetadata?.dateTime,
        location: file.location,
        fileSize: fileSize,
        mediaType: metadata == null ? null : file.pubMagicMetadata!.mediaType,
        motionVideoIndex: metadata == null ? null : file.pubMagicMetadata!.mvi,
        dimensions: file.hasDimensions
            ? (width: file.width, height: file.height)
            : null,
      );
      if (!updated) return false;

      if (file.localDateTime != null) {
        file.localDateTime = file.metadataWallClock;
      }
      file.fileSize = fileSize;
      file.metadataVersion = kProcessingVersion;
      return true;
    } catch (e, s) {
      _logger.warning("Failed to process ${file.tag}", e, s);
      return false;
    }
  }

  Future<void> _updateLocationAndDimensions(
    EnteFile file,
    File originFile,
    Location? embeddedLocation,
  ) async {
    if (Location.isValidLocation(embeddedLocation)) {
      file.location = embeddedLocation;
    }
    final shouldFetchAssetLocation = !Location.isValidLocation(file.location);
    if (shouldFetchAssetLocation || !file.hasDimensions) {
      final asset = await file.getAsset;
      if (asset != null) {
        if (!file.hasDimensions) {
          applyDisplayDimensions(
            file,
            asset.orientatedWidth,
            asset.orientatedHeight,
          );
        }
        if (shouldFetchAssetLocation) {
          final latLong = await asset.latlngAsync();
          if (latLong != null) {
            file.location = Location(
              latitude: latLong.latitude,
              longitude: latLong.longitude,
            );
          }
        }
      }
    }

    await updateLocationFromEmbeddedMetadata(file, originFile, null);
  }
}
