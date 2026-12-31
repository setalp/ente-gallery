import "dart:async";

import 'package:logging/logging.dart';
import 'package:media_extension/media_extension_action_types.dart';
import "package:photos/db/ml/db.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/utils/bg_task_utils.dart";
import "package:shared_preferences/shared_preferences.dart";

class AppLifecycleService {
  static const String keyLastAppOpenTime = "last_app_open_time";

  final _logger = Logger("AppLifecycleService");

  bool isForeground = false;
  DateTime foregroundedAt = DateTime.now();
  late int _lastCacheCheck;
  MediaExtentionAction mediaExtensionAction = MediaExtentionAction(
    action: IntentAction.main,
  );
  late SharedPreferences _preferences;

  static final AppLifecycleService instance =
      AppLifecycleService._privateConstructor();

  AppLifecycleService._privateConstructor();

  void init(SharedPreferences preferences) {
    _preferences = preferences;
    _lastCacheCheck = DateTime.now().microsecondsSinceEpoch;
  }

  // Pausing can interrupt the worker handoff. Only a successful reload
  // consumes updates, and changes during that reload belong to the next pass.
  Future<void> refreshBackgroundCaches(
    Future<void> Function(int) refresh, {
    bool Function()? isCurrent,
    bool workerPending = false,
  }) async {
    final started = DateTime.now().microsecondsSinceEpoch;
    await _preferences.reload();
    if (isCurrent != null && !isCurrent()) return;
    await refresh(_lastCacheCheck);
    // The worker may have already dated a change it has yet to publish.
    if (!workerPending && (isCurrent == null || isCurrent())) {
      _lastCacheCheck = started;
    }
  }

  void setMediaExtensionAction(MediaExtentionAction mediaExtensionAction) {
    _logger.info("App invoked via ${mediaExtensionAction.action}");
    this.mediaExtensionAction = mediaExtensionAction;
  }

  void onAppInForeground(String reason) {
    _logger.info("App in foreground via $reason");
    isForeground = true;
    foregroundedAt = DateTime.now();
  }

  void onAppInBackground(String reason) {
    _logger.info("App in background $reason");
    if (isForeground) {
      _preferences.setInt(
        keyLastAppOpenTime,
        DateTime.now().microsecondsSinceEpoch,
      );
    } else {
      _logger.info("App already in background, skipping open time update");
    }
    isForeground = false;
    unawaited(MLDataDB.releaseVectorIndexes());
  }

  int getLastAppOpenTime() {
    return _preferences.getInt(keyLastAppOpenTime) ?? 0;
  }
}

// A pause can interrupt either cache pass. Serialize reads across resumes,
// but never hold the coordinator while waiting for the worker to detach.
class BackgroundCacheHandoff {
  BackgroundCacheHandoff(this._reload);

  final Future<void> Function(int since) _reload;
  late final _refreshes = SyncCoordinator(_refresh);
  Object? _active;
  bool _workerPending = false;

  void cancel() => _active = null;

  Future<void> resume({
    required bool observeWorker,
    void Function()? onInitialRefresh,
  }) async {
    final resume = _active = Object();
    // A queued refresh can start during the probe. Keep its checkpoint
    // unchanged until we know the worker has exited.
    _workerPending = observeWorker;
    if (observeWorker) {
      final active = await BgTaskUtils.backgroundPipelineActive();
      if (_active != resume) return;
      _workerPending = active != false;
    }
    await _refreshes.request();
    if (_active != resume) return;
    onInitialRefresh?.call();

    while (_workerPending && _active == resume) {
      final running = await BgTaskUtils.backgroundPipelineActive();
      if (_active != resume || running == null) return;
      if (!running) {
        _workerPending = false;
        await _refreshes.request();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<void> _refresh() async {
    final resume = _active;
    if (resume == null) return;
    try {
      await AppLifecycleService.instance.refreshBackgroundCaches(
        _reload,
        isCurrent: () => _active == resume,
        workerPending: _workerPending,
      );
    } catch (error, stack) {
      AppLifecycleService.instance._logger.warning(
        "Could not reload background changes",
        error,
        stack,
      );
    }
  }
}
