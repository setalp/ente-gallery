import "dart:async";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:media_kit/media_kit.dart";
import "package:media_kit_video/media_kit_video.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/resume_video_event.dart";
import "package:photos/events/video_mute_changed_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/viewer/file/pip/pip_session.dart";
import "package:photos/ui/viewer/file/video_control/gallery_video_controls.dart";
import "package:photos/ui/viewer/file/video_widget_media_kit_common.dart"
    as common;
import "package:photos/utils/gallery_entry_policy.dart";

class VideoWidgetMediaKit extends StatefulWidget {
  final EnteFile file;
  final String? tagPrefix;
  final FullScreenRequestCallback? playbackCallback;
  final Function(bool)? shouldDisableScroll;
  final bool isGuestView;
  final bool isFromMemories;
  final bool isActive;
  final bool? isAudioMutedOverride;
  final ValueNotifier<double> playbackSpeed;
  final Function({required int memoryDuration})? onFinalFileLoad;

  const VideoWidgetMediaKit(
    this.file, {
    this.tagPrefix,
    this.playbackCallback,
    this.shouldDisableScroll,
    required this.isGuestView,
    this.isFromMemories = false,
    required this.isActive,
    this.isAudioMutedOverride,
    required this.playbackSpeed,
    this.onFinalFileLoad,
    super.key,
  });

  @override
  State<VideoWidgetMediaKit> createState() => _VideoWidgetMediaKitState();
}

class _VideoWidgetMediaKitState extends State<VideoWidgetMediaKit> {
  final Logger _logger = Logger("VideoWidgetMediaKitNew");
  late final player = Player();
  VideoController? controller;
  late StreamSubscription<PauseVideoEvent> pauseVideoSubscription;
  late StreamSubscription<ResumeVideoEvent> resumeVideoSubscription;
  StreamSubscription<VideoMuteChangedEvent>? _muteSubscription;
  bool _unavailable = false;
  StreamSubscription<String>? _playbackErrors;
  final _transformationController = TransformationController();
  bool _isZooming = false;
  PipRestore? _pipResume;

  bool get _canPlay => mounted && widget.isActive && canPlayVideo(context);

  @override
  void initState() {
    _logger.info(
      'initState for ${widget.file.generatedID} with tag ${widget.file.tag} and name ${widget.file.displayName}',
    );
    super.initState();
    _pipResume = PipSession.resumeFor(widget.file)?.restore;
    loadOriginal();

    pauseVideoSubscription = Bus.instance.on<PauseVideoEvent>().listen((event) {
      if (event.fileTag != null && event.fileTag != widget.file.tag) return;
      controller?.player.pause();
    });
    resumeVideoSubscription = Bus.instance.on<ResumeVideoEvent>().listen((
      event,
    ) {
      if (_canPlay) controller?.player.play();
    });
    if (!widget.isFromMemories) {
      _muteSubscription = Bus.instance.on<VideoMuteChangedEvent>().listen((
        event,
      ) {
        controller?.player.setVolume(event.isMuted ? 0.0 : 100.0);
      });
    }
    wakeLockService.updateWakeLock(
      enable: true,
      wakeLockFor: WakeLockFor.videoPlayback,
    );
  }

  @override
  void didUpdateWidget(covariant VideoWidgetMediaKit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller != null && oldWidget.isActive != widget.isActive) {
      _canPlay ? player.play() : player.pause();
    }
    if (controller != null &&
        oldWidget.isAudioMutedOverride != widget.isAudioMutedOverride) {
      _applyVolume();
    }
  }

  void loadOriginal() async {
    try {
      final asset = await widget.file.getAsset;
      // Android trash assets may report that they do not exist.
      final url = asset != null && (widget.file.isTrash || await asset.exists)
          ? await asset.getMediaUrl()
          : null;
      if (!mounted) return;
      if (url != null && isLocalGalleryMediaSource(url)) {
        await _setVideoController(url);
        return;
      }
    } catch (e, s) {
      _logger.warning("Could not load local video", e, s);
    }
    _showUnavailable();
  }

  void _showUnavailable() {
    if (!mounted || _unavailable) return;
    setState(() => _unavailable = true);
    widget.onFinalFileLoad?.call(memoryDuration: 1);
  }

  @override
  void dispose() {
    pauseVideoSubscription.cancel();
    resumeVideoSubscription.cancel();
    _muteSubscription?.cancel();
    _playbackErrors?.cancel();
    if (_playbackErrors != null) player.dispose();
    _transformationController.dispose();
    wakeLockService.updateWakeLock(
      enable: false,
      wakeLockFor: WakeLockFor.videoPlayback,
    );
    super.dispose();
  }

  void _onInteractionLockChanged(bool shouldLock) {
    if (_isZooming != shouldLock) {
      setState(() {
        _isZooming = shouldLock;
      });
    }
    widget.shouldDisableScroll?.call(shouldLock);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // During zoom, keep this recognizer out of multi-touch gesture arenas.
      onVerticalDragUpdate: widget.isGuestView || _isZooming
          ? null
          : (d) {
              if (ModalRoute.of(context)?.isCurrent != true) return;
              if (d.delta.dy > dragSensitivity) {
                unawaited(Navigator.maybePop(context));
              } else if (d.delta.dy < (dragSensitivity * -1)) {
                showDetailsSheet(context, widget.file);
              }
            },
      child: Center(
        child: _unavailable
            ? Text(
                context.strings.galleryVideoUnavailable,
                style: const TextStyle(color: fillBaseDark),
              )
            : controller != null
            ? common.VideoWidget(
                widget.file,
                controller!,
                widget.playbackCallback,
                transformationController: _transformationController,
                onInteractionLockChanged: _onInteractionLockChanged,
                isFromMemories: widget.isFromMemories,
                playbackSpeed: widget.playbackSpeed,
              )
            : const Center(
                child: EnteLoadingWidget(
                  size: 32,
                  color: fillBaseDark,
                  padding: 0,
                ),
              ),
      ),
    );
  }

  Future<void> _setVideoController(String url) async {
    _playbackErrors = player.stream.error.listen((_) => _showUnavailable());
    await player.setPlaylistMode(
      localSettings.shouldLoopVideo() ? PlaylistMode.single : PlaylistMode.none,
    );
    if (!mounted || _unavailable) return;
    setState(() => controller = VideoController(player));
    _applyVolume();
    final play = _canPlay && _pipResume == null;
    await player.open(Media(url), play: play);
    if (!mounted || _unavailable) return;
    final duration = player.state.duration.inSeconds;
    widget.onFinalFileLoad?.call(memoryDuration: duration == 0 ? 10 : duration);
    unawaited(_resumeFromPipIfNeeded());
  }

  Future<void> _resumeFromPipIfNeeded() async {
    final resume = _pipResume;
    if (resume == null) return;
    try {
      // media_kit ignores seeks until the stream's duration is known.
      if (player.state.duration == Duration.zero) {
        await player.stream.duration.firstWhere(
          (duration) => duration > Duration.zero,
        );
      }
      await player.seek(resume.position);
      PipSession.resumed(resume);
      if (resume.isPlaying &&
          mounted &&
          _canPlay &&
          PipSession.canPlay(context)) {
        await player.play();
      }
    } catch (e) {
      _logger.info("Could not continue from picture in picture: $e");
    } finally {
      _pipResume = null;
      unawaited(EntePip.finishRestore());
    }
  }

  void _applyVolume() {
    final mutedOverride = widget.isAudioMutedOverride;
    if (mutedOverride != null) {
      player.setVolume(mutedOverride ? 0.0 : 100.0);
    } else if (!widget.isFromMemories) {
      player.setVolume(localSettings.isMuted() ? 0.0 : 100.0);
    }
  }
}
