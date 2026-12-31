import "package:logging/logging.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/services/machine_learning/semantic_search/query_result.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;

class ClipVectorDB {
  static final Logger _logger = Logger("ClipVectorDB");

  final MLDataDB _mlDataDB;

  ClipVectorDB._(this._mlDataDB);

  static final instance = ClipVectorDB._(MLDataDB.instance);
  Future<bool> isReady() async {
    try {
      return await _mlDataDB.fillState(rust.Index.clip) ==
          rust.FillState.filled;
    } catch (e, s) {
      _logger.warning(
        "Clip vector index readiness check failed, treating it as not ready",
        e,
        s,
      );
      return false;
    }
  }

  Future<void> warmup() async {
    final stopwatch = Stopwatch()..start();
    final stats = await (await _mlDataDB.store).stats(index: rust.Index.clip);
    _logger.info(
      "Clip vector index warmed up with ${stats.liveCount} vectors in ${stopwatch.elapsedMilliseconds} ms",
    );
  }

  Future<List<QueryResult>> searchSimilaritiesWithinThreshold(
    List<double> query,
    double minimumSimilarity,
  ) async {
    if (!await isReady()) {
      throw StateError(
        "ClipVectorDB index is not filled, cannot run similarity search",
      );
    }
    final matches = await (await _mlDataDB.store).search(
      index: rust.Index.clip,
      query: query,
      limit: null,
      maxDistance: 1.0 - minimumSimilarity,
      exact: true,
      allowedKeys: null,
    );
    return [
      for (final match in matches)
        QueryResult(int.parse(match.key), 1.0 - match.distance),
    ];
  }
}
