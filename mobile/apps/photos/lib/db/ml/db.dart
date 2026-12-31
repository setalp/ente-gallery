import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:logging/logging.dart";
import "package:path/path.dart" show join;
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/common/base.dart";
import "package:photos/db/ml/ml_exclusive_operation.dart";
import "package:photos/db/ml/rust_db_model_mappers.dart" as mappers;
import "package:photos/events/embedding_updated_event.dart";
import "package:photos/models/ml/clip.dart";
import "package:photos/models/ml/face/face.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/src/rust/api/ml_indexing_api.dart" show MlAnalysis;

class MLDataDB {
  static final Logger _logger = Logger("MLDataDB");
  static const _clipFillBlocker = "clip_vector_db_migration_in_progress";
  MLDataDB._privateConstructor();

  static const localGalleryDatabaseName = "ente.ml.offline.db";
  static final localGalleryInstance = MLDataDB._privateConstructor();
  static MLDataDB get instance => localGalleryInstance;

  Future<rust.MlStore>? _dbFuture;

  Future<rust.MlStore> get store async {
    final future = _dbFuture ??= _openDatabase();
    try {
      return await future;
    } catch (e) {
      if (e is! DatabaseDowngradeError && identical(_dbFuture, future)) {
        _dbFuture = null;
      }
      rethrow;
    }
  }

  Future<rust.MlStore> _openDatabase() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final String path = join(documentsDirectory.path, localGalleryDatabaseName);
    _logger.info("Opening rust ML DB access: DB path $path");
    try {
      return await rust.MlStore.open(path: path);
    } on rust.MlDbError_Downgrade catch (e) {
      throw DatabaseDowngradeError(e.message);
    }
  }

  Future<rust.FillState> fillState(rust.Index index) async =>
      (await store).fillState(index: index);

  static Future<void> releaseVectorIndexes() async {
    if (instance._dbFuture == null) return;
    try {
      await (await instance.store).release();
    } catch (e, s) {
      _logger.warning("Failed to release vector indexes", e, s);
    }
  }

  Future<void> checkMigrateFillClipVectorDB({bool force = false}) =>
      _checkMigrateFillIndex(
        rust.Index.clip,
        force: force,
        operation: MlOperation.clipVectorMigration,
        blocker: _clipFillBlocker,
        fill: (db) => db.fillClipIndex(force: force),
      );

  Future<void> _checkMigrateFillIndex(
    rust.Index index, {
    required bool force,
    required MlOperation operation,
    required String blocker,
    required Future<rust.FillReport> Function(rust.MlStore db) fill,
  }) async {
    if (!force && await fillState(index) == rust.FillState.filled) {
      return;
    }
    await runMlOperationExclusive(
      operation,
      () => _fillIndex(index, blocker: blocker, fill: fill),
      waitDeadline: kMlMigrationLockWaitDeadline,
    );
  }

  Future<void> _fillIndex(
    rust.Index index, {
    required String blocker,
    required Future<rust.FillReport> Function(rust.MlStore db) fill,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      computeController.blockCompute(blocker: blocker);
      final report = await fill(await store);
      _logger.info(
        "${index.name} index fill ${report.outcome.name} in ${stopwatch.elapsedMilliseconds} ms: rows=${report.rows}, indexed=${report.indexed}, skipped=${report.skipped}, resumed=${report.resumed}",
      );
    } finally {
      stopwatch.stop();
      computeController.unblockCompute(blocker: blocker);
    }
  }

  Future<Map<int, int>> faceIndexedFileIds({
    int minimumMlVersion = faceMlVersion,
  }) async =>
      (await store).faceIndexedFileIds(minimumMlVersion: minimumMlVersion);

  Future<Set<String>> getPersonClusterIDs(String personID) async =>
      (await store).getPersonClusterIds(personId: personID);

  Future<Map<String, int>> clusterIdToFaceCount() async =>
      (await store).clusterIdToFaceCount();

  Future<FaceWithoutEmbedding?> getCoverFaceForPerson({
    required int recentFileID,
    String? personID,
    String? avatarFaceId,
    String? clusterID,
  }) async {
    final db = await store;
    final row = await db.getCoverFaceForPerson(
      recentFileId: recentFileID,
      personId: personID,
      avatarFaceId: avatarFaceId,
      clusterId: clusterID,
    );
    return row == null ? null : mappers.toFaceWithoutEmbedding(row);
  }

  Future<List<FaceWithoutEmbedding>?> getFacesForGivenFileID(
    int fileUploadID,
  ) async {
    final db = await store;
    final rows = await db.getFacesForGivenFileId(fileUploadId: fileUploadID);
    return rows.isEmpty
        ? null
        : rows.map(mappers.toFaceWithoutEmbedding).toList();
  }

  Future<String?> getClusterIDForFaceID(String faceID) async =>
      (await store).getClusterIdForFaceId(faceId: faceID);

  Future<Iterable<String>> getFaceIDsForCluster(String clusterID) async =>
      (await store).getFaceIdsForCluster(clusterId: clusterID);

  Future<List<String>> getFaceIDsForClusterOrderedByScore(
    String clusterID, {
    int limit = 10,
  }) async => (await store).getFaceIdsForClusterOrderedByScore(
    clusterId: clusterID,
    limit: limit,
  );

  Future<Set<String>> getFaceIDsForPerson(String personID) async =>
      (await store).getFaceIdsForPerson(personId: personID);

  Future<List<String>> getFaceIDsForPersonOrderedByScore(
    String personID, {
    int limit = 10,
  }) async => (await store).getFaceIdsForPersonOrderedByScore(
    personId: personID,
    limit: limit,
  );

  Future<Map<String, String?>> getFaceIdsToClusterIds(
    Iterable<String> faceIds,
  ) async => (await store).getFaceIdsToClusterIds(faceIds: faceIds.toList());

  Future<Map<int, Set<String>>> getFileIdToClusterIds() async =>
      (await store).getFileIdToClusterIds();

  Future<void> moveFaceToCluster(String faceID, String clusterID) async {
    try {
      await (await store).forceUpdateClusterIds(
        faceIdToClusterId: {faceID: clusterID},
      );
    } on rust.MlDbError_StaleClusteringRun {
      // Reindexing removed this detection before the write.
    }
  }

  Future<void> ungroupPerson(String personID) async =>
      (await store).ungroupPerson(personId: personID);

  Future<Set<int>> getErroredFileIDs() async {
    final db = await store;
    final fileIDs = await db.getErroredFileIds();
    return fileIDs.inner.toSet();
  }

  Future<void> deleteFaceIndexForFiles(List<int> fileIDs) async => (await store)
      .deleteFaceIndexForFiles(fileIds: Int64List.fromList(fileIDs));

  Future<int> getUnclusteredFaceCount() async =>
      (await store).getUnclusteredFaceCount();

  Future<List<String>?> assignClusterToPerson({
    required String personID,
    required String clusterID,
    required String sourceClusterID,
    required String? faceID,
  }) async {
    try {
      return await (await store).assignClusterToPerson(
        personId: personID,
        clusterId: clusterID,
        sourceClusterId: sourceClusterID,
        faceId: faceID,
      );
    } on rust.MlDbError_StaleClusteringRun {
      return null;
    }
  }

  Future<void> removeClusterToPerson({
    required String personID,
    required String clusterID,
  }) async => (await store).removeClusterToPerson(
    personId: personID,
    clusterId: clusterID,
  );

  Future<Map<int, Set<String>>> getFileIdToClusterIDSet(
    String personID,
  ) async => (await store).getFileIdToClusterIdSet(personId: personID);

  Future<Map<int, Set<String>>> getFileIdToClusterIDSetForCluster(
    Set<String> clusterIDs,
  ) async =>
      (await store).getFileIdToClusterIdSetForCluster(clusterIds: clusterIDs);

  Future<Map<String, String>> getClusterIDToPersonID() async =>
      (await store).getClusterIdToPersonId();

  Future<Map<int, int>> clipIndexedFileWithVersion() async =>
      (await store).clipIndexedFileWithVersion();

  Future<int> getClipIndexedFileCount({
    int minimumMlVersion = clipMlVersion,
  }) async =>
      (await store).getClipIndexedFileCount(minimumMlVersion: minimumMlVersion);

  Future<Set<int>> getFullyIndexedFileIds() async {
    final db = await store;
    final fileIDs = await db.getFullyIndexedFileIds();
    return fileIDs.inner.toSet();
  }

  Future<void> storeSkippedAnalysis(
    int fileID, {
    required bool faces,
    required bool clip,
  }) async {
    await (await store).putMlData(
      fileId: fileID,
      faces: faces
          ? [mappers.toFaceRow(Face.empty(fileID, error: true))]
          : null,
      clip: clip
          ? mappers.toClipEmbeddingRow(ClipEmbedding.empty(fileID))
          : null,
    );
    if (clip) Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> storeAnalysis(MlAnalysis analysis) async {
    await (await store).storeAnalysis(analysis: analysis);
    if (analysis.clipRan()) Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> deleteClipEmbeddings(List<int> fileIDs) async {
    await (await store).deleteClip(fileIds: Int64List.fromList(fileIDs));
    Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> putFaceIdCachedForPersonOrCluster(
    String personOrClusterId,
    String faceID,
  ) async => (await store).putFaceIdCachedForPersonOrCluster(
    personOrClusterId: personOrClusterId,
    faceId: faceID,
  );

  Future<String?> getFaceIdUsedForPersonOrCluster(
    String personOrClusterId,
  ) async => (await store).getFaceIdUsedForPersonOrCluster(
    personOrClusterId: personOrClusterId,
  );

  Future<void> removeFaceIdCachedForPersonOrCluster(
    String personOrClusterID,
  ) async => (await store).removeFaceIdCachedForPersonOrCluster(
    personOrClusterId: personOrClusterID,
  );

  Future<Set<String>> getClustersForMemoryLane(Set<String> assigned) async =>
      (await store).getClustersForMemoryLane(assigned: assigned);
}
