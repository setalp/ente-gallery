import "dart:async" show Timer, unawaited;

import "package:flutter/foundation.dart";
import "package:logging/logging.dart";
import "package:photos/core/cache/lru_map.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/clip_vector_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/semantic_search/clip_similarity_scan.dart";
import "package:photos/services/machine_learning/semantic_search/query_result.dart";
import "package:photos/services/machine_learning/webgpu_execution_policy.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;
import "package:synchronized/synchronized.dart";

class SemanticSearchService {
  static final _logger = Logger("SemanticSearchService");
  SemanticSearchService._privateConstructor();

  static final SemanticSearchService instance =
      SemanticSearchService._privateConstructor();

  final LRUMap<String, List<double>> _queryEmbeddingCache = LRUMap(20);
  static const kMinimumSimilarityThreshold = 0.175;
  MLDataDB get _mlDataDB => MLDataDB.localGalleryInstance;
  ClipVectorDB get _vectorDB => ClipVectorDB.instance;

  bool _textModelIsLoaded = false;
  Future<void>? _textModelLoad;
  Future<void>? _textModelRelease;
  Timer? _textModelUnloadTimer;
  int _pendingTextEncodes = 0;
  final _textEncodeLock = Lock();
  static const _textModelIdleTimeout = Duration(minutes: 2);

  static const Duration _vectorDbMigrationDelay = Duration(seconds: 10);
  Future<void>? _prepareVectorDbFuture;

  Future<(String, List<EnteFile>)>? _searchScreenRequest;
  String? _latestPendingQuery;

  Future<void> init() async {
    if (!hasGrantedMLConsent) return;

    unawaited(_prepareVectorDbForSearch());
  }

  Future<void> prepareForInteractiveSearch() async {
    if (!hasGrantedMLConsent) return;

    unawaited(_prepareVectorDbForSearch());
    await _loadTextModel();
  }

  bool isMagicSearchEnabledAndReady() {
    return hasGrantedMLConsent && _textModelIsLoaded;
  }

  Future<void> _prepareVectorDbForSearch() {
    _prepareVectorDbFuture ??= _prepareVectorDbForSearchInternal();
    return _prepareVectorDbFuture!;
  }

  Future<void> _prepareVectorDbForSearchInternal() async {
    try {
      if (!hasGrantedMLConsent) return;
      if (!await _vectorDB.isReady()) {
        await Future.delayed(_vectorDbMigrationDelay);
        if (!hasGrantedMLConsent) return;
        await _mlDataDB.checkMigrateFillClipVectorDB();
      }
      if (await _vectorDB.isReady()) {
        await _vectorDB.warmup();
      }
    } catch (e, s) {
      _logger.severe("Failed to prepare VectorDB for search", e, s);
    } finally {
      _prepareVectorDbFuture = null;
    }
  }

  // Use only for interactive search. Concurrent calls all resolve with the
  // latest query's results.
  Future<(String, List<EnteFile>)> searchScreenQuery(String query) async {
    if (hasGrantedMLConsent) await _loadTextModel();
    if (!isMagicSearchEnabledAndReady()) {
      return (query, <EnteFile>[]);
    }
    if (_searchScreenRequest != null) {
      _latestPendingQuery = query;
      return _searchScreenRequest!;
    }
    _searchScreenRequest = _runSearchScreenQuery(query);
    return _searchScreenRequest!;
  }

  Future<(String, List<EnteFile>)> _runSearchScreenQuery(String query) async {
    try {
      final result = await getMatchingFiles(query);
      if (_latestPendingQuery == null) {
        return (query, result);
      }
    } catch (_) {
      if (_latestPendingQuery == null) {
        rethrow;
      }
    } finally {
      _searchScreenRequest = null;
    }
    final newQuery = _latestPendingQuery!;
    _latestPendingQuery = null;
    return searchScreenQuery(newQuery);
  }

  Future<List<EnteFile>> getMatchingFiles(
    String query, {
    double? similarityThreshold,
  }) async {
    bool showThreshold = false;
    if (query.startsWith(RegExp(r"0\.\d+"))) {
      final parts = query.split(" ");
      final threshold = double.tryParse(parts[0]);
      if (parts.length > 1 && threshold != null) {
        similarityThreshold = threshold;
        query = parts.sublist(1).join(" ");
        showThreshold = true;
      }
    }
    final textEmbedding = await _getTextEmbedding(query);

    final minimumSimilarity =
        similarityThreshold ?? kMinimumSimilarityThreshold;
    // An indexing run can acknowledge pending edits during the search.
    final pending = await FilesDB.instance.pendingEditIds();
    final similarityResults = await _getSimilarities(
      {query: textEmbedding},
      minimumSimilarityMap: {query: minimumSimilarity},
    );
    final queryResults = similarityResults[query] ?? <QueryResult>[];
    final files = await SearchService.instance.getSemanticMatches(
      queryResults.map((e) => e.id).where((id) => !pending.contains(id)),
    );
    final results = <EnteFile>[];
    // A missing match may be on an unmounted volume or outside current access.
    for (final result in queryResults) {
      final file = files[result.id];
      if (file != null) {
        if (showThreshold) {
          file.debugCaption = result.score.toStringAsFixed(3);
        }
        results.add(file);
      }
    }

    return results;
  }

  Future<Map<String, List<int>>> getMatchingFileIDsForCommonQueries(
    Map<String, double> queryToScore,
  ) async {
    final queries = queryToScore.keys.toList(growable: false);
    final pending = await FilesDB.instance.pendingEditIds();
    final matches = await (await _mlDataDB.store).discoverMatches(
      queries: [
        for (final query in queries)
          rust.DiscoverQuery(
            query: query,
            minimumSimilarity: queryToScore[query]!,
          ),
      ],
    );
    return {
      for (final (index, query) in queries.indexed)
        query: matches[index].inner
            .where((id) => !pending.contains(id))
            .toList(),
    };
  }

  Future<void> _loadTextModel() {
    if (_textModelIsLoaded) {
      _scheduleTextModelUnload();
      return Future.value();
    }
    _textModelUnloadTimer?.cancel();
    return _textModelLoad ??= _loadTextModelOnce().whenComplete(
      () => _textModelLoad = null,
    );
  }

  Future<void> _loadTextModelOnce() async {
    _logger.info("Initializing ClipText");
    try {
      await _textModelRelease;
      await _encodeText("warm up text encoder");
      _textModelIsLoaded = true;
      _scheduleTextModelUnload();
      _logger.info("Clip text model loaded");
    } catch (e, s) {
      _logger.severe("Clip text loading failed", e, s);
    }
  }

  void _scheduleTextModelUnload() {
    _textModelUnloadTimer?.cancel();
    _textModelUnloadTimer = _pendingTextEncodes == 0
        ? Timer(_textModelIdleTimeout, _unloadTextModel)
        : null;
  }

  void _unloadTextModel() {
    _textModelUnloadTimer = null;
    if (!_textModelIsLoaded) return;
    _textModelIsLoaded = false;
    _textModelRelease = _releaseTextModel().whenComplete(
      () => _textModelRelease = null,
    );
  }

  Future<void> _releaseTextModel() async {
    try {
      await rust_ml.releaseClipTextModel();
      _logger.info("Released clip text model");
    } catch (e, s) {
      _logger.warning("Could not release clip text model", e, s);
    }
  }

  Future<List<double>> _getTextEmbedding(String query) async {
    _logger.info("Searching for ${kDebugMode ? query : ''}");
    final cachedResult = _queryEmbeddingCache.get(query);
    if (cachedResult != null) {
      return cachedResult;
    }
    _pendingTextEncodes++;
    _textModelUnloadTimer?.cancel();
    try {
      final textEmbedding = await _encodeText(query);
      _textModelIsLoaded = true;
      _queryEmbeddingCache.put(query, textEmbedding);
      return textEmbedding;
    } finally {
      _pendingTextEncodes--;
      if (_textModelIsLoaded) _scheduleTextModelUnload();
    }
  }

  Future<List<double>> _encodeText(String text) async {
    try {
      final assetsDir = await MLModelDownloadService.instance
          .ensureClipTextDownloaded();
      final enableWebGpu = await webGpuExecutionPolicy.isEligible();
      return await _textEncodeLock.synchronized(
        () => _runClipText(text, assetsDir, enableWebGpu),
      );
    } on ModelDownloadNetworkException catch (e, s) {
      _logger.warning(
        "Could not run clip text because model is unavailable",
        e,
        s,
      );
      rethrow;
    } on RustCorruptModelException catch (e) {
      _logger.severe("Rust ML reported a corrupt model at ${e.modelPath}");
      rethrow;
    } catch (e, s) {
      _logger.severe("Could not run clip text", e, s);
      rethrow;
    }
  }

  Future<List<double>> _runClipText(
    String text,
    String assetsDir,
    bool enableWebGpu,
  ) async {
    await rust_ml.setMlExecutionConfig(enableWebgpu: enableWebGpu);
    try {
      final result = await rust_ml.runClipTextRust(
        req: rust_ml.RunClipTextRequest(text: text, assetsDir: assetsDir),
      );
      return List<double>.from(result.embedding, growable: false);
    } on rust_ml.RustMlError_CorruptModel catch (e) {
      throw RustCorruptModelException(e.message);
    } on rust_ml.RustMlError_ModelDownloadNetwork catch (e) {
      throw ModelDownloadNetworkException(e.message);
    }
  }

  Future<Map<String, List<QueryResult>>> _getSimilarities(
    Map<String, List<double>> textQueryToEmbeddingMap, {
    required Map<String, double> minimumSimilarityMap,
  }) async {
    if (await _canUseVectorDbForSearch()) {
      final startTime = DateTime.now();
      try {
        final queryResults = await _computeSimilaritiesWithVectorDb(
          textQueryToEmbeddingMap,
          minimumSimilarityMap,
        );
        final endTime = DateTime.now();
        _logger.info(
          "computingSimilarities (vector index) took for ${textQueryToEmbeddingMap.length} queries " +
              (endTime.millisecondsSinceEpoch -
                      startTime.millisecondsSinceEpoch)
                  .toString() +
              "ms",
        );
        return queryResults;
      } catch (e, s) {
        _logger.severe(
          "VectorDB similarity search failed, falling back to a full scan",
          e,
          s,
        );
      }
    }

    final startTime = DateTime.now();
    final Map<String, List<QueryResult>> queryResults = await ClipSimilarityScan
        .instance
        .computeSimilarities(textQueryToEmbeddingMap, minimumSimilarityMap);
    final endTime = DateTime.now();
    _logger.info(
      "computingSimilarities (full scan) took for ${textQueryToEmbeddingMap.length} queries " +
          (endTime.millisecondsSinceEpoch - startTime.millisecondsSinceEpoch)
              .toString() +
          "ms",
    );
    return queryResults;
  }

  Future<Map<String, List<QueryResult>>> _computeSimilaritiesWithVectorDb(
    Map<String, List<double>> textQueryToEmbeddingMap,
    Map<String, double> minimumSimilarityMap,
  ) async {
    final queryResults = <String, List<QueryResult>>{};
    for (final entry in textQueryToEmbeddingMap.entries) {
      final query = entry.key;
      final minimumSimilarity = minimumSimilarityMap[query]!;
      final textEmbedding = entry.value;
      queryResults[query] = await _vectorDB.searchSimilaritiesWithinThreshold(
        textEmbedding,
        minimumSimilarity,
      );
    }
    return queryResults;
  }

  Future<bool> _canUseVectorDbForSearch() async {
    if (!hasGrantedMLConsent) return false;
    if (await _vectorDB.isReady()) return true;
    // Keep interactive search responsive: prepare/migrate in the background and
    // immediately fall back to a full similarity scan for this request.
    unawaited(_prepareVectorDbForSearch());
    return false;
  }
}
