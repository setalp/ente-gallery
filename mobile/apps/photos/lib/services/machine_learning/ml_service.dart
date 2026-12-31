import "dart:async";
import "dart:io" show Platform;

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/compute_control_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/ml_models_ready_event.dart";
import "package:photos/main.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/graph_face_clustering.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_indexing_runtime.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/machine_learning/semantic_search/semantic_search_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" show RegroupPolicy;
import "package:photos/utils/face/face_thumbnail_cache.dart";
import "package:photos/utils/ml_util.dart";
import "package:photos/utils/ram_check_util.dart";

class MLService {
  final _logger = Logger("MLService");

  MLService._privateConstructor();
  static final instance = MLService._privateConstructor();

  bool _isInitialized = false;

  bool get showClusteringIsHappening => _clusteringIsHappening;

  bool debugIndexingDisabled = false;
  bool _clusteringIsHappening = false;
  bool _faceRegroupAllowedInBackground = false;
  bool get _canRegroupFaces => !isProcessBg || _faceRegroupAllowedInBackground;
  bool _mlControllerStatus = false;
  final Set<MlRunControl> _runControls = {};
  MlRunControl? _activeRunControl;
  Timer? _deniedRunRetryTimer;
  Timer? _predownloadLocalModelsTimer;

  static const _kPredownloadLocalModelsDelay = Duration(seconds: 10);
  static const _kDeniedRunRetryDelay = Duration(seconds: 15);

  bool get isRunningML =>
      MlProcessLock.instance.activeOperation == MlOperation.fullRun;

  static const _kForceClusteringFaceCountLocalGallery = 100;

  static const _clusteringCheckInterval = Duration(minutes: 5);

  Future<void> init() async {
    if (_isInitialized) {
      _schedulePredownloadLocalModels();
      return;
    }
    _logger.info("init called");

    await checkDeviceTotalRAM();

    Bus.instance.on<ComputeControlEvent>().listen((event) {
      if (!hasGrantedMLConsent) {
        return;
      }

      _mlControllerStatus = event.shouldRun;
      if (_mlControllerStatus) {
        _logger.info(
          "MLController allowed running ML, faces indexing starting",
        );
        // Background start is driven manually from _runMinimally to avoid
        // duplicate runAllML invocations in the same cycle.
        if (!isProcessBg) {
          unawaited(runAllML());
        }
      } else {
        _logger.info(
          "MLController stopped running ML, stopping any active ML run",
        );
        stopActiveRun(MlStopReason.controller);
      }
    });
    Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
      if (event.hasNewLocalDiscovery &&
          !isProcessBg &&
          hasGrantedMLConsent &&
          localSettings.isMLLocalIndexingEnabled) {
        triggerML();
      }
    });
    Bus.instance.on<MLModelsReadyEvent>().listen((_) {
      if (!isProcessBg && hasGrantedMLConsent) {
        triggerML();
        unawaited(SemanticSearchService.instance.init());
      }
    });
    _syncMlControllerStatusForBg();

    _isInitialized = true;
    _schedulePredownloadLocalModels();
    _logger.info('init done');
  }

  void _syncMlControllerStatusForBg() {
    if (!isProcessBg || !hasGrantedMLConsent) {
      return;
    }
    _mlControllerStatus = computeController.shouldRunCompute;
    _logger.info(
      "Background init synced MLController status to $_mlControllerStatus",
    );
  }

  Future<void> _maybePredownloadLocalModels() async {
    if (isProcessBg) {
      return;
    }
    if (!hasGrantedMLConsent) {
      return;
    }
    if (!localSettings.isMLLocalIndexingEnabled) {
      _logger.info(
        "Skipping ML model predownload because local indexing is disabled",
      );
      return;
    }
    if (MLModelDownloadService.instance.areModelsDownloaded(
      onlyIndexingModels: false,
    )) {
      return;
    }
    try {
      await MLModelDownloadService.instance.ensureModelsDownloaded(
        onlyIndexingModels: false,
      );
    } catch (e, s) {
      _logger.warning("Failed to predownload local ML models", e, s);
    }
  }

  void _schedulePredownloadLocalModels() {
    if (isProcessBg || _predownloadLocalModelsTimer?.isActive == true) {
      return;
    }
    _predownloadLocalModelsTimer = Timer(_kPredownloadLocalModelsDelay, () {
      _predownloadLocalModelsTimer = null;
      unawaited(_maybePredownloadLocalModels());
    });
  }

  Future<MlRunDisposition> runAllML({
    bool force = false,
    bool allowImageIndexing = true,
    bool allowFaceRegroup = false,
    int? maxFilesToIndex,
    MlRunControl? control,
    Duration? lockWait,
  }) async {
    final runControl = control ?? MlRunControl();
    // A latched stop always wins, force included.
    if (runControl.stopRequested) {
      _logger.info(
        "runAllML skipped, stop already requested "
        "(${runControl.stopReason?.name})",
      );
      return MlRunDisposition.stopped;
    }
    if (isRunningML) {
      _logger.info("runAllML called while already running, skipping");
      _scheduleDeniedRunRetry();
      return MlRunDisposition.denied;
    }
    if (!hasGrantedMLConsent) {
      _logger.info("runAllML called without ML consent, skipping");
      return MlRunDisposition.denied;
    }
    if (force) {
      _mlControllerStatus = true;
    }
    if (!_canRunMLFunction(function: "AllML") && !force) {
      return MlRunDisposition.denied;
    }
    if (!force && !computeController.shouldRunCompute) {
      return MlRunDisposition.denied;
    }
    var disposition = MlRunDisposition.completed;
    try {
      final attempt = await _runExclusiveWithControl(
        MlOperation.fullRun,
        runControl,
        () async {
          disposition = await _runAllMLProtected(
            force: force,
            allowImageIndexing: allowImageIndexing,
            allowFaceRegroup: allowFaceRegroup,
            maxFilesToIndex: maxFilesToIndex,
            control: runControl,
          );
        },
        lockWait: lockWait,
      );
      if (attempt != MlLockAttempt.ran) {
        _logger.info("runAllML denied the ml process lock (${attempt.name})");
        disposition = MlRunDisposition.denied;
        _scheduleDeniedRunRetry();
      }
    } catch (e, s) {
      _logger.severe("runAllML failed", e, s);
      disposition = MlRunDisposition.failed;
    }
    return disposition;
  }

  // FG-only: one coalesced retry after a lock denial, because the natural
  // ComputeControlEvent re-trigger only fires on an interaction or health
  // transition — without this, an untouched device would stall until the
  // next user interaction. Preconditions are re-validated when it fires.
  void _scheduleDeniedRunRetry() {
    if (isProcessBg) return;
    if (_deniedRunRetryTimer != null) return;
    _deniedRunRetryTimer = Timer(_kDeniedRunRetryDelay, () {
      _deniedRunRetryTimer = null;
      if (!hasGrantedMLConsent) return;
      if (MlProcessLock.instance.isBusy) {
        _scheduleDeniedRunRetry();
        return;
      }
      triggerML();
    });
  }

  Future<MlRunDisposition> _runAllMLProtected({
    required bool force,
    required bool allowImageIndexing,
    required bool allowFaceRegroup,
    required int? maxFilesToIndex,
    required MlRunControl control,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before sync");
      return MlRunDisposition.stopped;
    }
    final mlDataDB = MLDataDB.localGalleryInstance;
    try {
      _faceRegroupAllowedInBackground = allowFaceRegroup;
      final int unclusteredFacesCount = await mlDataDB
          .getUnclusteredFaceCount();
      if (unclusteredFacesCount > _kForceClusteringFaceCountLocalGallery) {
        _logger.info(
          "There are $unclusteredFacesCount unclustered faces, doing clustering first",
        );
        await _clusterAllImages(control: control, caughtUp: false);
      }
      if (control.stopRequested) {
        _logRunStopped(control, "after initial clustering");
        return MlRunDisposition.stopped;
      }
      var caughtUp = false;
      if (allowImageIndexing && localSettings.isMLLocalIndexingEnabled) {
        caughtUp = await _indexAllImages(
          control: control,
          maxFilesToIndex: maxFilesToIndex,
        );
      }
      if (control.stopRequested) {
        _logRunStopped(control, "before final clustering");
        return MlRunDisposition.stopped;
      }
      await _clusterAllImages(control: control, caughtUp: caughtUp);
      if (control.stopRequested) {
        _logRunStopped(control, "before post-run cache scheduling");
        return MlRunDisposition.stopped;
      }
      if (_mlControllerStatus == true) {
        await magicCacheService.updateCache(forced: force);
        if (control.stopRequested) {
          _logRunStopped(control, "after magic cache refresh");
          return MlRunDisposition.stopped;
        }
        await memoriesCacheService.updateCache(forced: force, control: control);
        if (control.stopRequested) {
          _logRunStopped(control, "after memories cache refresh");
          return MlRunDisposition.stopped;
        }
      }
      return MlRunDisposition.completed;
    } finally {
      _faceRegroupAllowedInBackground = false;
      _logger.info("ML finished running");
    }
  }

  void _logRunStopped(MlRunControl control, String where) {
    _logger.info("ML run stopped $where (${control.stopReason?.name})");
  }

  Future<MlLockAttempt> _runExclusiveWithControl(
    MlOperation operation,
    MlRunControl control,
    Future<void> Function() body, {
    Duration? lockWait,
  }) async {
    _runControls.add(control);
    try {
      return await MlProcessLock.instance.tryRunExclusive(
        operation,
        () async {
          _installRunControl(control);
          try {
            await body();
          } finally {
            _clearRunControl(control);
          }
        },
        background: isProcessBg,
        waitForAvailability: lockWait != null,
        waitDeadline: lockWait,
      );
    } finally {
      _runControls.remove(control);
    }
  }

  void _installRunControl(MlRunControl control) {
    _activeRunControl = control;
    control.attachOnStop(() {
      MLIndexingRuntime.instance.shouldPauseIndexingAndClustering = true;
    });
  }

  // The indexing stop flag is cleared here, from the outer run cleanup, and
  // nowhere else: a durable stop must survive stage-level finally blocks.
  void _clearRunControl(MlRunControl control) {
    control.detachOnStop();
    if (identical(_activeRunControl, control)) {
      _activeRunControl = null;
    }
    MLIndexingRuntime.instance.shouldPauseIndexingAndClustering = false;
  }

  void triggerML() {
    if (_mlControllerStatus) {
      unawaited(runAllML());
    }
  }

  void stopActiveRun(MlStopReason reason) {
    for (final control in _runControls.toList(growable: false)) {
      control.requestStop(reason);
    }
  }

  Future<bool> _indexAllImages({
    required MlRunControl control,
    int? maxFilesToIndex,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before indexing started");
      return false;
    }
    if (!_canRunMLFunction(function: "Indexing")) return false;

    bool rustRuntimePrepared = false;
    var replacedFaces = false;
    try {
      _logger.info('starting image indexing');
      await MLModelDownloadService.instance.ensureModelsDownloaded(
        onlyIndexingModels: true,
      );
      if (control.stopRequested) return false;
      var nextMemoriesCheck = DateTime.now();
      var nextClusteringCheck = DateTime.now().add(_clusteringCheckInterval);
      Future<void> afterIndexingBatch() async {
        final now = DateTime.now();
        if (!_canRegroupFaces ||
            control.stopRequested ||
            now.isBefore(nextMemoriesCheck)) {
          return;
        }
        nextMemoriesCheck = now.add(const Duration(seconds: 15));
        final refreshMemories = await memoriesCacheService
            .shouldRefreshAfterIndexing();
        if (control.stopRequested ||
            (!refreshMemories && now.isBefore(nextClusteringCheck))) {
          return;
        }
        nextClusteringCheck = now.add(_clusteringCheckInterval);
        if (await MLDataDB.localGalleryInstance.getUnclusteredFaceCount() > 0) {
          if (rustRuntimePrepared) {
            await MLIndexingRuntime.instance.releaseRustRuntime();
            rustRuntimePrepared = false;
          }
          if (control.stopRequested ||
              !await _clusterAllImages(control: control, caughtUp: false)) {
            return;
          }
        }
        if (refreshMemories && !control.stopRequested) {
          await memoriesCacheService.updateCache(control: control);
        }
      }

      final filesToIndex = await getLocalGalleryFilesForMlIndexing();
      int fileAnalyzedCount = 0;
      int fileAttemptCount = 0;
      final Stopwatch stopwatch = Stopwatch()..start();

      bool stopRun = false;
      for (final chunk in filesToIndex.chunks(fileDownloadMlLimit)) {
        if (control.stopRequested) {
          _logRunStopped(control, "between indexing chunks");
          break;
        }
        if (!localSettings.isMLLocalIndexingEnabled) break;
        if (!rustRuntimePrepared) {
          await MLIndexingRuntime.instance.prepareRustRuntime();
          rustRuntimePrepared = true;
        }
        final futures = <Future<void>>[];
        final completedEdits = <int>[];
        final instructions = maxFilesToIndex == null
            ? chunk
            : chunk.take(maxFilesToIndex - fileAttemptCount);
        for (final instruction in instructions) {
          if (control.stopRequested) {
            _logRunStopped(control, "between indexing instructions");
            stopRun = true;
            break;
          }
          futures.add(
            _processImage(instruction).then<void>((analyzed) {
              if (!analyzed) return;
              if (instruction.pendingEditID case final id?) {
                completedEdits.add(id);
              }
              fileAnalyzedCount++;
              replacedFaces |= instruction.replacesFaces;
            }),
          );
        }
        fileAttemptCount += futures.length;
        // Drain: work that was already started must complete (and commit)
        // before this run can exit and release the process lock.
        await Future.wait(futures);
        await FilesDB.instance.completeMlEdits(completedEdits);
        // The foreground can resume and check for changes between batches.
        if (isProcessBg && replacedFaces) {
          await GraphFaceClustering.refreshCovers();
          replacedFaces = false;
        }
        if (stopRun) break;
        try {
          await afterIndexingBatch();
        } catch (e, s) {
          _logger.warning(
            'Could not update people or memories after indexing batch',
            e,
            s,
          );
        }
        if (fileAttemptCount == maxFilesToIndex) break;
      }
      if (fileAnalyzedCount > 0) {
        magicCacheService.queueUpdate();
      }
      final elapsedSeconds = stopwatch.elapsed.inSeconds;
      final average = fileAnalyzedCount == 0
          ? ""
          : " (avg of ${elapsedSeconds / fileAnalyzedCount} seconds per image)";
      _logger.info(
        "`indexAllImages()` finished. Analyzed $fileAnalyzedCount images, in $elapsedSeconds seconds$average",
      );
      _logStatus();
      return fileAttemptCount == filesToIndex.length && !control.stopRequested;
    } on RustCorruptModelException catch (e) {
      MLModelDownloadService.instance.invalidateModelDownloadCache();
      _logger.severe(
        "Stopping image indexing because Rust ML reported a corrupt model at ${e.modelPath}",
      );
    } catch (e, s) {
      _logger.severe("indexAllImages failed", e, s);
    } finally {
      await MLIndexingRuntime.instance.releaseRustRuntime();
      // Coalesce foreground refreshes and publish commits from a failed batch.
      if (replacedFaces) await GraphFaceClustering.refreshCovers();
    }
    return false;
  }

  Future<MlLockAttempt> clusterAllImages({bool force = false}) async {
    final control = MlRunControl();
    final attempt = await _runExclusiveWithControl(
      MlOperation.clustering,
      control,
      () => _clusterAllImages(force: force, control: control),
    );
    if (attempt != MlLockAttempt.ran) {
      _logger.info(
        "clusterAllImages denied the ml process lock (${attempt.name})",
      );
    }
    return attempt;
  }

  Future<bool> _clusterAllImages({
    required MlRunControl control,
    bool? caughtUp,
    bool force = false,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before clustering started");
      return false;
    }
    if (!_canRunMLFunction(function: "Clustering") && !force) return false;
    final mlDataDB = MLDataDB.localGalleryInstance;
    final regroup = force
        ? RegroupPolicy.now
        : _canRegroupFaces
        ? RegroupPolicy.whenDue
        : RegroupPolicy.never;
    _clusteringIsHappening = true;
    try {
      if (regroup == RegroupPolicy.never &&
          await mlDataDB.getUnclusteredFaceCount() == 0) {
        return true;
      }
      return await GraphFaceClustering(mlDataDB).cluster(
        regroup: regroup,
        caughtUp: caughtUp,
        control: control,
        loadFileIDs: _getLocalGalleryFileIDs,
        loadRejectedFaces: PersonService.instance.getRejectedFaceIDsByPerson,
      );
    } catch (e, s) {
      _logger.severe("`clusterAllImages` failed", e, s);
      return false;
    } finally {
      _clusteringIsHappening = false;
      if (isProcessBg) await MLDataDB.releaseVectorIndexes();
    }
  }

  Future<bool> _processImage(FileMLInstruction instruction) async {
    final mlDataDB = MLDataDB.localGalleryInstance;
    try {
      if (instruction.replacesFaces) {
        await invalidateEditedFaceCrops(instruction.fileKey);
      }
      final String filePath = await getImagePathForML(instruction.file);
      final MLResult? result = await MLIndexingRuntime.instance.analyzeImage(
        instruction,
        filePath,
      );
      if (result == null) {
        if (!(_activeRunControl?.stopRequested ?? false) &&
            !MLIndexingRuntime.instance.shouldPauseIndexingAndClustering) {
          _logger.severe(
            "Failed to analyze image with fileID: ${instruction.fileKey}",
          );
        }
        return false;
      }
      try {
        if (!result.ranML) return false;
        await mlDataDB.storeAnalysis(result.analysis);
      } finally {
        result.analysis.dispose();
      }

      _logger.info("ML result for fileID ${result.fileId} stored locally");
      return true;
    } catch (e, s) {
      final String format = instruction.file.displayName.split('.').last;
      final int? size = instruction.file.fileSize;
      final fileType = instruction.file.fileType;
      if (e is CouldNotRetrieveAnyFileData &&
          await _removeMissingLocalFileReference(instruction)) {
        return false;
      }
      if (e is RustCorruptModelException) {
        stopActiveRun(MlStopReason.corruptModel);
        _logger.severe(
          "Stopping ML indexing for fileID ${instruction.fileKey} "
          "(format $format, type $fileType, size $size) because Rust ML "
          "reported a corrupt model at ${e.modelPath}",
        );
        rethrow;
      }
      final bool acceptedIssue = isExpectedMlSkipError(e);
      if (acceptedIssue) {
        _logger.warning(
          "Skipping ML indexing for fileID ${instruction.fileKey} (format $format, type $fileType, size $size): ${formatExpectedMlSkipReasonForLogs(e)}",
        );
        await mlDataDB.storeSkippedAnalysis(
          instruction.fileKey,
          faces: instruction.shouldRunFaces,
          clip: instruction.shouldRunClip,
        );
        return true;
      }
      _logger.severe(
        "Failed to index file for fileID ${instruction.fileKey} (format $format, type $fileType, size $size).",
        e,
        s,
      );
      return false;
    }
  }

  Future<bool> _removeMissingLocalFileReference(
    FileMLInstruction instruction,
  ) async {
    final file = instruction.file;
    final localID = file.localID;
    if (!Platform.isAndroid || localID == null || localID.isEmpty) {
      return false;
    }
    try {
      if (await LocalMediaClient.instance.assetExists(localID) != false) {
        _logger.info("Retaining localID $localID: absence is not confirmed");
        return false;
      }
      if (file.localID != localID ||
          (file.uploadedFileID != null && file.uploadedFileID != -1)) {
        return false;
      }
      if (!await FilesDB.instance.deleteLocalFile(file)) return false;
      SearchService.instance.invalidateFileCaches();
      Bus.instance.fire(
        LocalPhotosUpdatedEvent(
          [file],
          type: EventType.deletedFromDevice,
          source: "mlMissingLocalFile",
        ),
      );
      _logger.info("Removed missing Android local file reference $localID");
      return true;
    } catch (e, s) {
      _logger.warning("Could not clean up missing localID $localID", e, s);
      return false;
    }
  }

  bool _canRunMLFunction({required String function}) {
    if (_mlControllerStatus == false) {
      _logger.info(
        "Cannot run $function because MLController does not allow it",
      );
      _logStatus();
      return false;
    }
    if (debugIndexingDisabled) {
      _logger.info(
        "Cannot run $function because debugIndexingDisabled is true",
      );
      _logStatus();
      return false;
    }
    return true;
  }

  Future<Iterable<int>> _getLocalGalleryFileIDs() async {
    final files = await SearchService.instance.getAllFilesForSearch();
    final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
      files.map((file) => file.localID).whereType<String>(),
    );
    return ids.values;
  }

  void _logStatus() {
    final String status =
        '''
    Local indexing: ${localSettings.isMLLocalIndexingEnabled}
    canRunMLController: $_mlControllerStatus
    activeOperation: ${MlProcessLock.instance.activeOperation?.name}
    stopRequested: ${_activeRunControl?.stopRequested} (reason: ${_activeRunControl?.stopReason?.name})
    debugIndexingDisabled: $debugIndexingDisabled
    ''';
    _logger.info(status);
  }
}
