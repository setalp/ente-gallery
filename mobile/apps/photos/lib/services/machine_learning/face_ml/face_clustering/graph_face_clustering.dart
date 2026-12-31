import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/utils/face/face_thumbnail_cache.dart";

class GraphFaceClustering {
  static final Logger _logger = Logger("GraphFaceClustering");
  static const _maxStaleAttempts = 3;
  static const _regroupedAtKey = "graph_face_clustering.regrouped_at";
  static const _updatedAtKey = "graph_face_clustering.updated_at";

  static int get lastRegroupedAt =>
      ServiceLocator.instance.prefs.getInt(_regroupedAtKey) ?? 0;

  static void refreshCoversIfChangedSince(int timeInMicroseconds) {
    final prefs = ServiceLocator.instance.prefs;
    if (lastRegroupedAt > timeInMicroseconds) {
      // A background engine can replace faces without changing their IDs.
      _refreshCovers(includeCrops: true);
    } else if ((prefs.getInt(_updatedAtKey) ?? 0) > timeInMicroseconds) {
      clearCachedFaceIDsForPersonsAndClusters();
      Bus.instance.fire(PeopleChangedEvent(mayHavePersonJoins: true));
    }
  }

  static Future<bool> _recordChange(String key) => ServiceLocator.instance.prefs
      .setInt(key, DateTime.now().microsecondsSinceEpoch);

  static Future<void> refreshCovers() async {
    if (isProcessBg) await _recordChange(_regroupedAtKey);
    _refreshCovers();
  }

  static void _refreshCovers({bool includeCrops = false}) {
    clearCachedFaceIDsForPersonsAndClusters(includeCrops: includeCrops);
    Bus.instance.fire(PeopleChangedEvent(type: PeopleEventType.regroupedFaces));
  }

  final MLDataDB _mlDataDB;

  GraphFaceClustering(this._mlDataDB);

  Future<bool> cluster({
    required rust.RegroupPolicy regroup,
    required bool? caughtUp,
    required MlRunControl control,
    required Future<Iterable<int>> Function() loadFileIDs,
    required Future<Map<String, List<String>>> Function() loadRejectedFaces,
  }) async {
    final store = await _mlDataDB.store;
    for (var attempt = 1; attempt <= _maxStaleAttempts; attempt++) {
      if (control.stopRequested) return false;
      final expectedEpoch = await store.clusterMutationEpoch();
      final fileIDs = await loadFileIDs();
      final rejectedFaces = await loadRejectedFaces();
      if (control.stopRequested) return false;
      try {
        final clustering = await store.clusterFacesByGraph(
          fileIds: Int64List.fromList(fileIDs.toList()),
          regroup: regroup,
          caughtUp: caughtUp,
          expectedEpoch: expectedEpoch,
          rejectedFaces: rejectedFaces,
        );
        return await _settle(clustering);
      } on rust.MlDbError_StaleClusteringRun {
        _logger.info(
          "Graph face clustering aborted as stale "
          "(attempt $attempt/$_maxStaleAttempts)",
        );
      }
    }
    return false;
  }

  Future<bool> _settle(rust.GraphClustering clustering) async {
    List<String>? joins;
    switch (clustering) {
      case rust.GraphClustering_Deferred():
        _logger.info("Graph face clustering waits for a full regroup");
        return false;
      case rust.GraphClustering_UpToDate():
        return true;
      case rust.GraphClustering_Updated(
        :final newFaces,
        :final joinedExisting,
        :final newGroups,
        :final loneFaces,
        :final personJoins,
        :final personJoinFaces,
        :final joinedClusters,
        :final elapsedMs,
      ):
        _logger.info(
          "Placed $newFaces new faces in $elapsedMs ms: $joinedExisting joined "
          "existing clusters, $newGroups new groups, $loneFaces alone; "
          "$personJoins clusters ($personJoinFaces faces) joined persons",
        );
        if (personJoins > 0) joins = joinedClusters;
      case rust.GraphClustering_Regrouped(
        :final reason,
        :final faces,
        :final groups,
        :final loneFaces,
        :final keptIds,
        :final movedFaces,
        :final personJoins,
        :final personJoinFaces,
        :final joinedClusters,
        :final graphBuildMs,
        :final elapsedMs,
      ):
        if (personJoins > 0) joins = joinedClusters;
        _logger.info(
          "Regrouped $faces faces (${reason.name}) in $elapsedMs ms, "
          "graph $graphBuildMs ms: $groups groups, $loneFaces alone, "
          "$keptIds ids kept, $movedFaces faces moved, "
          "$personJoins groups ($personJoinFaces faces) joined persons",
        );
    }
    try {
      if (joins != null) {
        await PersonService.instance.reconcilePersonJoins(joins);
      }
    } finally {
      // Rust has committed even if local metadata reconciliation fails.
      if (clustering is rust.GraphClustering_Regrouped) {
        await refreshCovers();
      } else {
        if (isProcessBg) await _recordChange(_updatedAtKey);
        joins?.forEach(clearCachedFaceID);
        Bus.instance.fire(
          PeopleChangedEvent(mayHavePersonJoins: joins != null),
        );
      }
    }
    return true;
  }
}
