import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/notification_event.dart";
import "package:photos/events/tab_changed_event.dart";
import "package:photos/models/home_tab.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_indexing_runtime.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/machine_learning/ml_service.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/ui/settings/ml/ml_consent_sheet.dart";
import "package:photos/ui/settings/ml/ml_user_dev_screen.dart";
import "package:photos/utils/ml_util.dart";

class MachineLearningSettingsPage extends StatefulWidget {
  const MachineLearningSettingsPage({super.key});

  @override
  State<MachineLearningSettingsPage> createState() =>
      _MachineLearningSettingsPageState();
}

class _MachineLearningSettingsPageState
    extends State<MachineLearningSettingsPage> {
  Timer? _timer;
  int _titleTapCount = 0;
  Timer? _advancedOptionsTimer;
  bool _isEnabling = false;
  bool _isCheckingModelsOnDisk = true;

  @override
  void initState() {
    super.initState();
    wakeLockService.updateWakeLock(
      enable: true,
      wakeLockFor: WakeLockFor.machineLearningSettingsScreen,
    );
    computeController.forceOverrideML(turnOn: true);
    unawaited(_checkModelsOnDisk());
    _advancedOptionsTimer = Timer.periodic(const Duration(seconds: 7), (timer) {
      _titleTapCount = 0;
    });
  }

  Future<void> _checkModelsOnDisk() async {
    final models = MLModelDownloadService.instance;
    try {
      await models.syncDownloadStateFromDisk();
    } catch (e, s) {
      Logger(
        "MachineLearningSettingsPage",
      ).warning("Failed to check ML models on disk", e, s);
    }
    if (!mounted) return;
    setState(() => _isCheckingModelsOnDisk = false);
    if (models.areModelsDownloaded(onlyIndexingModels: false)) return;

    void fetchMissingModels() {
      if (hasGrantedMLConsent && localSettings.isMLLocalIndexingEnabled) {
        models.triggerModelsDownload(onlyIndexingModels: false);
      }
    }

    fetchMissingModels();
    _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (models.areModelsDownloaded(onlyIndexingModels: false)) {
        timer.cancel();
      } else {
        fetchMissingModels();
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    super.dispose();
    wakeLockService.updateWakeLock(
      enable: false,
      wakeLockFor: WakeLockFor.machineLearningSettingsScreen,
    );
    computeController.forceOverrideML(turnOn: false);
    _timer?.cancel();
    _advancedOptionsTimer?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final hasEnabled = hasGrantedMLConsent;

    if (!hasEnabled || _isEnabling) {
      return _buildDisabledMLScreen(context);
    }

    return _buildEnabledMLScreen(context);
  }

  Widget _buildEnabledMLScreen(BuildContext context) {
    final colors = context.componentColors;

    return SettingsPageScaffold(
      title: context.strings.machineLearning,
      onTitleTap: _handleEnabledTitleTap,
      children: [
        Text(
          context.strings.galleryMLIndexingDescription,
          textAlign: TextAlign.left,
          style: TextStyles.mini.copyWith(color: colors.textLight),
        ),
        const SizedBox(height: 20),
        _getMlSettings(context),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildDisabledMLScreen(BuildContext context) => SettingsPageScaffold(
    title: context.strings.machineLearning,
    children: [
      const MLConsentDescription(),
      const SizedBox(height: 20),
      ButtonComponent(
        label: context.strings.mlConsent,
        isDisabled: _isEnabling,
        onTap: _enableAndOpenSearch,
      ),
    ],
  );

  void _handleEnabledTitleTap() {
    var shouldOpenDeveloperOptions = false;
    setState(() {
      _titleTapCount++;
      if (_titleTapCount >= 7) {
        _titleTapCount = 0;
        shouldOpenDeveloperOptions = true;
      }
    });

    if (!shouldOpenDeveloperOptions) {
      return;
    }
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const MLUserDeveloperOptions();
            },
          ),
        )
        .ignore();
  }

  Future<void> _enableAndOpenSearch() async {
    setState(() => _isEnabling = true);
    try {
      await enableMLConsent();
    } catch (_) {
      if (mounted) {
        setState(() => _isEnabling = false);
      }
      rethrow;
    }
    if (!mounted) return;
    Navigator.of(
      context,
    ).popUntil((route) => route.isFirst && !route.willHandlePopInternally);
    Bus.instance.fire(
      TabChangedEvent(searchTabIndex, TabChangedEventSource.mlConsent),
    );
  }

  Future<void> _disableMl() async {
    await setMLConsent(false);
    // Queue a memories cache refresh so People/Clip memories disappear on the
    // next scheduled recompute. We intentionally only queue here — the actual
    // recompute will be picked up by the next updateCache invocation.
    memoriesCacheService.queueUpdateCache();
    Bus.instance.fire(NotificationEvent());
    MLService.instance.stopActiveRun(MlStopReason.manual);
    unawaited(MLIndexingRuntime.instance.releaseRustRuntime());
    await memoriesCacheService.purgeMlOnlyMemoriesFromCache();
    if (mounted) {
      setState(() {});
    }
  }

  Widget _getMlSettings(BuildContext context) {
    final hasEnabled = hasGrantedMLConsent;
    if (!hasEnabled) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        MenuComponent(
          title: context.strings.enabled,
          leading: const HugeIcon(
            icon: HugeIcons.strokeRoundedToggleOn,
            size: IconSizes.small,
          ),
          trailing: ToggleSwitchComponent.async(
            value: () => hasEnabled,
            onChanged: _disableMl,
          ),
        ),
        const SizedBox(height: 8),
        MenuComponent(
          title: context.strings.galleryModelDownloadsOverMobileData,
          trailing: ToggleSwitchComponent.async(
            value: () => localSettings.downloadModelsOverMobileData,
            onChanged: () async {
              await localSettings.setDownloadModelsOverMobileData(
                !localSettings.downloadModelsOverMobileData,
              );
              await MLModelDownloadService.instance.onDownloadPolicyChanged();
              if (mounted) setState(() {});
            },
          ),
        ),
        const SizedBox(height: 8),
        MenuComponent(
          title: context.strings.localIndexing,
          leading: const HugeIcon(
            icon: HugeIcons.strokeRoundedCpu,
            size: IconSizes.small,
          ),
          trailing: ToggleSwitchComponent.async(
            value: () => localSettings.isMLLocalIndexingEnabled,
            onChanged: () async {
              final localIndexing = await localSettings.toggleLocalMLIndexing();
              await MLModelDownloadService.instance.onDownloadPolicyChanged();
              if (localIndexing) memoriesCacheService.queueUpdateCache();
              Bus.instance.fire(NotificationEvent());
              if (localIndexing) {
                unawaited(MLService.instance.runAllML(force: true));
              } else {
                MLService.instance.stopActiveRun(MlStopReason.manual);
                unawaited(MLIndexingRuntime.instance.releaseRustRuntime());
              }

              if (mounted) {
                setState(() {});
              }
            },
          ),
        ),
        const SizedBox(height: 12),
        _isCheckingModelsOnDisk ||
                MLModelDownloadService.instance.areIndexingModelsDownloaded ||
                !localSettings.isMLLocalIndexingEnabled
            ? const MLStatusWidget()
            : const ModelLoadingState(),
      ],
    );
  }
}

class ModelLoadingState extends StatefulWidget {
  const ModelLoadingState({super.key});

  @override
  State<ModelLoadingState> createState() => _ModelLoadingStateState();
}

class _ModelLoadingStateState extends State<ModelLoadingState> {
  StreamSubscription<(String, int, int)>? _progressStream;
  final Map<String, (int, int)> _progressMap = {};

  @override
  void initState() {
    super.initState();
    _progressStream = MLModelDownloadService.instance.progressStream.listen((
      event,
    ) {
      final String model = event.$1;
      String title = "";
      if (model == "clip-image") {
        title = "Image Model";
      } else if (model == "clip-text") {
        title = "Text Model";
      } else if (model == "face-detection") {
        title = "Face Detection Model";
      } else if (model == "face-embedding") {
        title = "Face Embedding Model";
      }
      if (title.isNotEmpty && event.$3 > 0) {
        _progressMap[title] = (event.$2, event.$3);
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    super.dispose();
    _progressStream?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Spacing.sm, top: 6, bottom: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.strings.status.toUpperCase(),
              style: TextStyles.mini.copyWith(color: colors.textLight),
            ),
          ),
        ),
        const SizedBox(height: 8),
        FutureBuilder(
          future: MLModelDownloadService.instance.canDownloadModels(),
          builder: (context, snapshot) {
            String title = "";
            List<List<dynamic>> leadingIcon = HugeIcons.strokeRoundedLoading03;
            if (snapshot.hasData) {
              if (snapshot.data!) {
                title = context.strings.checkingModels;
                leadingIcon = HugeIcons.strokeRoundedCloudDownload;
              } else {
                title = context.strings.waitingForWifi;
                leadingIcon = HugeIcons.strokeRoundedWifi02;
              }
            }
            return MenuComponent(
              title: title,
              leading: HugeIcon(icon: leadingIcon, size: IconSizes.small),
              trailing: EnteLoadingWidget(size: 12, color: colors.fillDark),
            );
          },
        ),
        ..._progressMap.entries.map((entry) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: MenuComponent(
              key: ValueKey(entry.value),
              title: entry.key,
              leading: const HugeIcon(
                icon: HugeIcons.strokeRoundedCloudDownload,
                size: IconSizes.small,
              ),
              trailing: Text(
                '${(entry.value.$1 * 100) ~/ entry.value.$2}%',
                style: TextStyles.mini.copyWith(color: colors.textLight),
              ),
            ),
          );
        }),
      ],
    );
  }
}

class MLStatusWidget extends StatefulWidget {
  const MLStatusWidget({super.key});

  @override
  State<MLStatusWidget> createState() => MLStatusWidgetState();
}

class MLStatusWidgetState extends State<MLStatusWidget> {
  Timer? _timer;
  bool _isDeviceHealthy = computeController.isDeviceHealthy;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (localSettings.isMLLocalIndexingEnabled) {
        MLService.instance.triggerML();
      }
      _isDeviceHealthy = computeController.isDeviceHealthy;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Spacing.sm, top: 6, bottom: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.strings.status.toUpperCase(),
              style: TextStyles.mini.copyWith(color: colors.textLight),
            ),
          ),
        ),
        const SizedBox(height: 8),
        FutureBuilder(
          future: getIndexStatus(),
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              final int indexedFiles = snapshot.data!.indexedItems;
              final int pendingFiles = snapshot.data!.pendingItems;
              final int total = indexedFiles + pendingFiles;

              if (localSettings.isMLLocalIndexingEnabled &&
                  !_isDeviceHealthy &&
                  pendingFiles > 0) {
                return Text(
                  context.strings.indexingPausedStatusDescription,
                  style: TextStyles.mini.copyWith(color: colors.textLight),
                );
              }

              return Column(
                children: [
                  MenuComponent(
                    key: ValueKey("pending_items_$pendingFiles"),
                    title: context.strings.processed,
                    leading: const HugeIcon(
                      icon: HugeIcons.strokeRoundedClock01,
                      size: IconSizes.small,
                    ),
                    trailing: Text(
                      total < 1
                          ? 'NA'
                          : pendingFiles == 0
                          ? '100%'
                          : '${(indexedFiles * 100.0 / total * 1.0).toStringAsFixed(2)}%',
                      style: TextStyles.mini.copyWith(color: colors.textLight),
                    ),
                  ),
                  if (MLService.instance.showClusteringIsHappening)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: MenuComponent(
                        title: context.strings.clusteringProgress,
                        leading: const HugeIcon(
                          icon: HugeIcons.strokeRoundedSparkles,
                          size: IconSizes.small,
                        ),
                        trailing: Text(
                          context.strings.currentlyRunning,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            }
            return const EnteLoadingWidget();
          },
        ),
      ],
    );
  }
}
