import "dart:io" show File;

import "package:flutter/services.dart" show PlatformException;
import "package:logging/logging.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;

final _logger = Logger("MlUtil");

class IndexStatus {
  final int indexedItems, pendingItems;

  IndexStatus(this.indexedItems, this.pendingItems);
}

class FileMLInstruction {
  final EnteFile file;
  final int fileKey;
  final bool shouldRunFaces;
  final bool shouldRunClip;
  final bool replacesFaces;
  final int? pendingEditID;

  FileMLInstruction({
    required this.file,
    required this.fileKey,
    required this.shouldRunFaces,
    required this.shouldRunClip,
    required this.replacesFaces,
    this.pendingEditID,
  });
}

Future<List<EnteFile>> _localFilesForML() async {
  final files = await SearchService.instance.getAllFilesForSearch();
  return files
      .where(
        (file) =>
            file.fileType != FileType.other &&
            (file.localID ?? '').isNotEmpty &&
            (file.uploadedFileID == null || file.uploadedFileID == -1),
      )
      .toList();
}

Future<IndexStatus> getIndexStatus() async {
  try {
    final indexedFileKeys = await MLDataDB.localGalleryInstance
        .getFullyIndexedFileIds();
    final files = await _localFilesForML();
    final localIds = await OfflineFilesDB.instance.ensureLocalIntIds(
      files.map((file) => file.localID!),
    );
    final indexed = localIds.values.where(indexedFileKeys.contains).length;
    _logger.info("IndexStatus: $indexed indexed of ${localIds.length} total");
    return IndexStatus(indexed, localIds.length - indexed);
  } catch (e, s) {
    _logger.severe('Error getting ML status', e, s);
    rethrow;
  }
}

Future<List<FileMLInstruction>> getLocalGalleryFilesForMlIndexing() async {
  _logger.info('getLocalGalleryFilesForMlIndexing called');
  final mlDataDB = MLDataDB.localGalleryInstance;
  // The indexing run already holds the ML lock. A missing CLIP result queues
  // both models while preserving face assignments until reindexing succeeds.
  final faceIndexedFileIDs = await mlDataDB.faceIndexedFileIds(
    minimumMlVersion: 0,
  );
  final pending = await FilesDB.instance.invalidatePendingEdits((ids) async {
    await mlDataDB.deleteClipEmbeddings(ids);
    await magicCacheService.removeEditedFiles(ids);
    await memoriesCacheService.removeEditedFiles(ids);
    SearchService.instance.invalidateFileCaches();
  }, retainUntilIndexed: faceIndexedFileIDs.containsKey);
  final Map<int, int> clipIndexedFileIDs = await mlDataDB
      .clipIndexedFileWithVersion();
  final Set<int> queuedFileIDs = {};

  final candidateFiles = await _localFilesForML();
  candidateFiles.sort((first, second) {
    final result = (second.creationTime ?? 0).compareTo(
      first.creationTime ?? 0,
    );
    if (result != 0) return result;
    return (second.generatedID ?? 0).compareTo(first.generatedID ?? 0);
  });
  final localIdToIntId = await OfflineFilesDB.instance.ensureLocalIntIds(
    candidateFiles.map((file) => file.localID!),
  );
  final List<FileMLInstruction> instructions = [];
  for (final enteFile in candidateFiles) {
    final localID = enteFile.localID!;
    final localIntId = localIdToIntId[localID];
    if (localIntId == null || !queuedFileIDs.add(localIntId)) {
      continue;
    }
    final shouldRunFaces = _shouldRunIndexingWithFileId(
      localIntId,
      faceIndexedFileIDs,
      faceMlVersion,
    );
    final shouldRunClip = _shouldRunIndexingWithFileId(
      localIntId,
      clipIndexedFileIDs,
      clipMlVersion,
    );
    if (!shouldRunFaces && !shouldRunClip) {
      continue;
    }
    final missingClip = !clipIndexedFileIDs.containsKey(localIntId);
    instructions.add(
      FileMLInstruction(
        file: enteFile,
        fileKey: localIntId,
        shouldRunFaces: shouldRunFaces || missingClip,
        shouldRunClip: shouldRunClip,
        pendingEditID: pending.remove(localIntId),
        replacesFaces:
            missingClip && faceIndexedFileIDs.containsKey(localIntId),
      ),
    );
  }
  // Unmounted files keep their keys. A replaced MediaStore ID never can.
  if (pending.isNotEmpty) {
    final mapped = await OfflineFilesDB.instance.getLocalIdsForIntIds(
      pending.keys,
    );
    await FilesDB.instance.completeMlEdits([
      for (final edit in pending.entries)
        if (!mapped.containsKey(edit.key)) edit.value,
    ]);
  }
  _logger.info(
    "Getting list of ${instructions.length} files to index for offline ML",
  );
  return instructions;
}

Future<String> getImagePathForML(EnteFile enteFile) async {
  String? imagePath;

  final stopwatch = Stopwatch()..start();
  File? file;
  final bool isVideo = enteFile.fileType == FileType.video;
  if (isVideo) {
    try {
      file = await getThumbnailFile(enteFile);
    } on PlatformException catch (e, s) {
      _logger.severe(
        "Could not get thumbnail for $enteFile due to PlatformException",
        e,
        s,
      );
      throw ThumbnailRetrievalException(e.toString(), s);
    }
  } else {
    try {
      file = await getFile(enteFile, isOrigin: true);
    } catch (e, s) {
      _logger.severe("Could not get file for $enteFile", e, s);
    }
    if (file != null) {
      final size = enteFile.fileSize ?? await file.length();
      if (size > maxFileDownloadSize) throw FileTooLargeForMLException(size);
    }
  }
  imagePath = file?.path;
  stopwatch.stop();
  _logger.info(
    "Getting file data for localID ${enteFile.localID} took ${stopwatch.elapsedMilliseconds} ms",
  );

  if (imagePath == null) {
    final fileIdentifier = "localID ${enteFile.localID}";
    _logger.severe(
      "Failed to get any data for enteFile with $fileIdentifier and format ${enteFile.displayName.split('.').last} and size ${enteFile.fileSize} since its file path is null (isVideo: $isVideo)",
    );
    throw CouldNotRetrieveAnyFileData();
  }

  return imagePath;
}

bool _shouldRunIndexingWithFileId(
  int fileId,
  Map<int, int> indexedFileIds,
  int newestVersion,
) {
  return !indexedFileIds.containsKey(fileId) ||
      indexedFileIds[fileId]! < newestVersion;
}

Future<MLResult> analyzeImageRust({
  required int enteFileID,
  required String imagePath,
  required bool runFaces,
  required bool runClip,
  required String assetsDir,
  required bool enableWebGpu,
}) async {
  try {
    await rust_ml.setMlExecutionConfig(enableWebgpu: enableWebGpu);

    final fileFormat = getExtension(imagePath);
    rust_ml.MlAnalysis analysis;
    try {
      analysis = await rust_ml.analyzeImageRust(
        req: rust_ml.AnalyzeImageRequest(
          fileId: enteFileID,
          imagePath: imagePath,
          runFaces: runFaces,
          runClip: runClip,
          assetsDir: assetsDir,
        ),
      );
    } on rust_ml.RustMlError_ModelDownloadNetwork catch (e) {
      throw ModelDownloadNetworkException(e.message);
    } on rust_ml.RustMlError_CorruptModel catch (e) {
      throw RustCorruptModelException(e.message);
    } on rust_ml.RustMlError_InvalidImage catch (e) {
      // A Rust image error is deterministic for this file. In particular, a
      // decode error may be a resource-limit rejection, so retrying it through
      // an unbounded Dart decoder can exhaust the mobile process.
      throw InvalidImageFormatException(
        "Rust image processing failed for fileID $enteFileID "
        "(format: $fileFormat); primary_error: $e",
      );
    } catch (e, s) {
      _logger.severe(
        "Rust pipeline failed (non-image) for fileID $enteFileID (format: $fileFormat)",
        e,
        s,
      );
      rethrow;
    }

    try {
      return _mlResult(analysis, enteFileID: enteFileID);
    } catch (_) {
      analysis.dispose();
      rethrow;
    }
  } catch (e, s) {
    if (e is ModelDownloadNetworkException ||
        e is RustCorruptModelException ||
        isExpectedMlSkipError(e)) {
      rethrow;
    }
    _logger.severe("Could not analyze image with Rust pipeline", e, s);
    rethrow;
  }
}

MLResult _mlResult(rust_ml.MlAnalysis analysis, {required int enteFileID}) =>
    MLResult(
      fileId: enteFileID,
      analysis: analysis,
      facesRan: analysis.facesRan(),
      clipRan: analysis.clipRan(),
      remoteFlags:
          mlIndexFlagRuntimeRust |
          (analysis.usedCoreml() ? mlIndexFlagCoreML : 0) |
          (analysis.usedWebgpu() ? mlIndexFlagWebGPU : 0),
    );

bool isExpectedMlSkipError(Object error) {
  return error is ThumbnailRetrievalException ||
      error is InvalidImageFormatException ||
      error is FileTooLargeForMLException;
}

String formatExpectedMlSkipReasonForLogs(Object error) {
  return switch (error) {
    InvalidImageFormatException() => "image decode failed",
    ThumbnailRetrievalException() => "thumbnail retrieval failed",
    FileTooLargeForMLException() => "file is too large for mobile indexing",
    _ => error.toString().split('\n').first.trim(),
  };
}
