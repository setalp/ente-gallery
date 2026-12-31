import "dart:async";

import "package:connectivity_plus/connectivity_plus.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/ml_consent_changed_event.dart";
import "package:photos/events/ml_models_ready_event.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/service_locator.dart"
    show hasGrantedMLConsent, localSettings;
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/model_download_policy.dart";
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;
import "package:synchronized/synchronized.dart";

class MLModelDownloadService {
  final _logger = Logger("MLModelDownloadService");

  final _downloadModelLock = Lock();
  final _progressController = StreamController<(String, int, int)>.broadcast();

  Stream<(String, int, int)> get progressStream => _progressController.stream;

  Future<String> getAssetsDirectory() async =>
      p.join((await getApplicationSupportDirectory()).path, "assets");

  final _activeDownloads = <rust_ml.ModelDownloadCancellation>{};
  int _downloadPolicyRevision = 0;

  final _activeModelDownloadTriggers = <bool>{};

  bool _areIndexingModelsDownloaded = false;
  bool _areNonIndexingModelsDownloaded = false;
  bool _retryOnlyIndexingModels = true;

  // ignore: cancel_subscriptions
  StreamSubscription<List<ConnectivityResult>>? _modelDownloadRetrySubscription;

  MLModelDownloadService._privateConstructor();
  static final instance = MLModelDownloadService._privateConstructor();
  factory MLModelDownloadService() => instance;

  bool get areIndexingModelsDownloaded => _areIndexingModelsDownloaded;

  bool areModelsDownloaded({required bool onlyIndexingModels}) {
    return _areIndexingModelsDownloaded &&
        (onlyIndexingModels || _areNonIndexingModelsDownloaded);
  }

  Future<bool> _isIndexingReady(String directory) =>
      rust_ml.areMlModelsDownloaded(
        assetsDir: directory,
        runFaces: true,
        runClip: true,
        includeClipText: false,
      );

  Future<void> syncDownloadStateFromDisk() async {
    final directory = await getAssetsDirectory();
    _areIndexingModelsDownloaded = await _isIndexingReady(directory);
    _areNonIndexingModelsDownloaded = await _isClipTextReady(directory);
  }

  void invalidateModelDownloadCache({bool includeNonIndexingModels = false}) {
    _areIndexingModelsDownloaded = false;
    if (includeNonIndexingModels) {
      _areNonIndexingModelsDownloaded = false;
    }
  }

  void triggerModelsDownload({required bool onlyIndexingModels}) {
    if (areModelsDownloaded(onlyIndexingModels: onlyIndexingModels) ||
        _activeModelDownloadTriggers.contains(onlyIndexingModels)) {
      return;
    }
    _activeModelDownloadTriggers.add(onlyIndexingModels);
    ensureModelsDownloaded(onlyIndexingModels: onlyIndexingModels)
        .whenComplete(
          () => _activeModelDownloadTriggers.remove(onlyIndexingModels),
        )
        .ignore();
  }

  Future<void> ensureModelsDownloaded({
    required bool onlyIndexingModels,
  }) async {
    // Cached image indexing can proceed during a text model download.
    if (onlyIndexingModels &&
        hasGrantedMLConsent &&
        await _isIndexingReady(await getAssetsDirectory())) {
      _areIndexingModelsDownloaded = true;
      return;
    }
    return _downloadModelLock.synchronized(() async {
      if (!hasGrantedMLConsent) {
        _logger.info("Skipping ML model download because ML consent is off");
        await _cancelModelDownloadRetry();
        throw const ModelDownloadNetworkException(
          "Machine learning is disabled",
        );
      }
      await syncDownloadStateFromDisk();
      if (areModelsDownloaded(onlyIndexingModels: onlyIndexingModels)) {
        await _cancelModelDownloadRetryIfComplete();
        return;
      }
      // Pausing new indexing does not disable searching an existing local index.
      if (!localSettings.isMLLocalIndexingEnabled) {
        _logger.info(
          "Skipping ML model download because local indexing is disabled",
        );
        await _cancelModelDownloadRetry();
        throw const ModelDownloadNetworkException("Local indexing is disabled");
      }

      // Background engines may consume already published models, but only the
      // foreground engine owns downloads and their connectivity/settings UI.
      if (isProcessBg) {
        throw const ModelDownloadNetworkException(
          'Open the app to download models',
        );
      }
      final goodInternet = await canDownloadModels();
      if (!goodInternet) {
        _logger.info(
          "Skipping ML model download because high bandwidth connectivity is unavailable",
        );
        _listenForHighBandwidthModelDownloadRetry(
          onlyIndexingModels: onlyIndexingModels,
        );
        throw const ModelDownloadNetworkException(
          "Waiting for an allowed connection",
        );
      }

      final downloadIndexing = !_areIndexingModelsDownloaded;
      final downloadText =
          !onlyIndexingModels && !_areNonIndexingModelsDownloaded;
      if (!downloadIndexing && !downloadText) return;

      _logger.info(
        onlyIndexingModels
            ? "Downloading indexing ML models"
            : "Downloading all ML models",
      );
      try {
        await _preloadModels(
          await getAssetsDirectory(),
          downloadIndexing: downloadIndexing,
          downloadText: downloadText,
        );
      } catch (e, s) {
        _logger.warning("ML model download deferred", e, s);
        _listenForHighBandwidthModelDownloadRetry(
          onlyIndexingModels: onlyIndexingModels,
        );
        rethrow;
      }
      if (!_areIndexingModelsDownloaded) {
        _areIndexingModelsDownloaded = true;
      }
      if (!onlyIndexingModels) {
        _areNonIndexingModelsDownloaded = true;
      }
      await _cancelModelDownloadRetryIfComplete();
      Bus.instance.fire(MLModelsReadyEvent());
      _logger.info(
        onlyIndexingModels
            ? "Downloaded indexing ML models"
            : "Downloaded all ML models",
      );
    });
  }

  // Text search can use an existing index while image indexing is paused or
  // waiting for other models. Do not queue it behind the indexing download.
  Future<String> ensureClipTextDownloaded() async {
    if (!hasGrantedMLConsent) {
      throw const ModelDownloadNetworkException("Machine learning is disabled");
    }
    final directory = await getAssetsDirectory();
    _areNonIndexingModelsDownloaded = await _isClipTextReady(directory);
    if (!_areNonIndexingModelsDownloaded) {
      await _preloadModels(
        directory,
        downloadIndexing: false,
        downloadText: true,
      );
      _areNonIndexingModelsDownloaded = true;
    }
    return directory;
  }

  Future<bool> _isClipTextReady(String directory) =>
      rust_ml.areMlModelsDownloaded(
        assetsDir: directory,
        runFaces: false,
        runClip: false,
        includeClipText: true,
      );

  Future<void> _preloadModels(
    String directory, {
    required bool downloadIndexing,
    required bool downloadText,
  }) => withDownloadPolicy((cancellation) async {
    await for (final update in rust_ml.preloadMlModels(
      assetsDir: directory,
      runFaces: downloadIndexing,
      runClip: downloadIndexing,
      includeClipText: downloadText,
      cancellation: cancellation,
    )) {
      switch (update) {
        case rust_ml.ModelDownloadEvent_Progress():
          _progressController.add((
            update.model,
            update.downloadedBytes.toInt(),
            update.totalBytes?.toInt() ?? 0,
          ));
        case rust_ml.ModelDownloadEvent_Failed():
          final error = update.error;
          if (error is rust_ml.RustMlError_ModelDownloadNetwork) {
            throw ModelDownloadNetworkException(error.message);
          }
          throw error;
      }
    }
  });

  /// The same per-request permission controls indexing, search and OCR models.
  /// A denied capability still lets Rust consume already published models.
  Future<T> withDownloadPolicy<T>(
    Future<T> Function(rust_ml.ModelDownloadCancellation) operation,
  ) async {
    rust_ml.ModelDownloadCancellation? cancellation;
    var connectionRevision = 0;
    final policyRevision = _downloadPolicyRevision;
    final connections = Connectivity().onConnectivityChanged.listen((values) {
      if (!permitsModelDownload(
        values,
        allowMobileData: localSettings.downloadModelsOverMobileData,
      )) {
        connectionRevision++;
        cancellation?.cancel();
      }
    });
    final consent = Bus.instance.on<MLConsentChangedEvent>().listen((event) {
      if (!event.enabled) {
        connectionRevision++;
        cancellation?.cancel();
      }
    });
    try {
      final revision = connectionRevision;
      final allowed =
          !isProcessBg &&
          hasGrantedMLConsent &&
          localSettings.isMLLocalIndexingEnabled &&
          await canDownloadModels();
      final token = rust_ml.ModelDownloadCancellation(
        allowDownloads:
            allowed &&
            revision == connectionRevision &&
            policyRevision == _downloadPolicyRevision,
      );
      cancellation = token;
      _activeDownloads.add(token);
      return await operation(token);
    } finally {
      await connections.cancel();
      await consent.cancel();
      final token = cancellation;
      if (token != null) {
        _activeDownloads.remove(token);
        token.cancel();
        token.dispose();
      }
    }
  }

  Future<void> onDownloadPolicyChanged() async {
    _downloadPolicyRevision++;
    for (final token in _activeDownloads) {
      token.cancel();
    }
    triggerModelsDownload(onlyIndexingModels: false);
  }

  Future<bool> canDownloadModels() async => permitsModelDownload(
    await Connectivity().checkConnectivity(),
    allowMobileData: localSettings.downloadModelsOverMobileData,
  );

  void _listenForHighBandwidthModelDownloadRetry({
    required bool onlyIndexingModels,
  }) {
    if (_modelDownloadRetrySubscription != null) {
      if (!onlyIndexingModels) {
        _retryOnlyIndexingModels = false;
      }
      return;
    }
    _retryOnlyIndexingModels = onlyIndexingModels;
    _logger.info(
      "Listening for high bandwidth connectivity to retry ML model download",
    );
    _modelDownloadRetrySubscription = Connectivity().onConnectivityChanged
        .listen(
          (connections) {
            unawaited(_retryModelDownloadIfHighBandwidth(connections));
          },
          onError: (Object e, StackTrace s) {
            _logger.warning(
              "Connectivity listener for ML model download retry failed",
              e,
              s,
            );
          },
        );
  }

  Future<void> _retryModelDownloadIfHighBandwidth(
    List<ConnectivityResult> connections,
  ) async {
    if (areModelsDownloaded(onlyIndexingModels: _retryOnlyIndexingModels)) {
      await _cancelModelDownloadRetry();
      return;
    }
    if (!hasGrantedMLConsent) {
      _logger.info(
        "Stopping ML model download retry because ML consent is off",
      );
      await _cancelModelDownloadRetry();
      return;
    }
    if (!localSettings.isMLLocalIndexingEnabled) {
      _logger.info(
        "Stopping ML model download retry because local indexing is disabled",
      );
      await _cancelModelDownloadRetry();
      return;
    }

    if (!permitsModelDownload(
      connections,
      allowMobileData: localSettings.downloadModelsOverMobileData,
    )) {
      return;
    }
    _logger.info("Allowed connectivity available, retrying ML model download");
    final onlyIndexingModels = _retryOnlyIndexingModels;
    // Keep the listener until success. Re-subscribing after every failed attempt
    // can receive an immediate connectivity event and create a retry loop.
    triggerModelsDownload(onlyIndexingModels: onlyIndexingModels);
  }

  Future<void> _cancelModelDownloadRetry() async {
    final subscription = _modelDownloadRetrySubscription;
    if (subscription == null) {
      return;
    }
    _modelDownloadRetrySubscription = null;
    _retryOnlyIndexingModels = true;
    await subscription.cancel();
  }

  Future<void> _cancelModelDownloadRetryIfComplete() async {
    if (_modelDownloadRetrySubscription == null) {
      return;
    }
    if (areModelsDownloaded(onlyIndexingModels: _retryOnlyIndexingModels)) {
      await _cancelModelDownloadRetry();
    }
  }
}
