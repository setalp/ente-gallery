import "dart:async";

import "package:ente_lock_screen/ui/app_lock.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/ui/viewer/file/detail_page.dart";

typedef PipResume = ({String tag, PipRestore restore, double speed});

class PipSession {
  PipSession._();

  static final _logger = Logger("PipSession");

  static EnteFile? _file;
  static String? _path;
  static double _speed = 1;
  static PipResume? _resume;
  static bool _isListening = false;

  static void willStart() {
    if (!_isListening) {
      _isListening = true;
      EntePip.fallbackRestoreHandler = _openViewer;
      Bus.instance
          .on<GuestViewEvent>()
          .map((event) => event.isGuestView)
          .distinct()
          .where((isGuestView) => isGuestView)
          .listen((_) => _stop());
    }
  }

  static void _stop() {
    _file = null;
    _path = null;
    _resume = null;
    EntePip.stop().ignore();
  }

  static void started(EnteFile file, String path, {required double speed}) {
    _file = file;
    _path = path;
    _speed = speed;
  }

  static bool canPlay(BuildContext context) =>
      !AppNavigationService.instance.isGuestViewActive &&
      !(AppLock.of(context)?.isHidingContent ?? false);

  static PipResume? resumeFor(EnteFile file) {
    final resume = _resume;
    return resume?.tag == file.tag ? resume : null;
  }

  static void resumed(PipRestore restore) {
    if (identical(_resume?.restore, restore)) _resume = null;
  }

  static bool handOver(
    BuildContext context,
    PipRestore restore, {
    required bool isShowingVideo,
    required Future<void> Function(Duration position) seek,
    required Future<void> Function() play,
    required Future<void> Function() pause,
  }) {
    if (!isShowingVideo || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return false;
    }
    if (!canPlay(context)) {
      _logger.info(
        "Skipping picture in picture playback while locked or in Guest View",
      );
      unawaited(seek(restore.position).catchError(_logContinueError));
      return false;
    }
    unawaited(() async {
      try {
        await seek(restore.position);
        if (context.mounted) {
          await (restore.isPlaying && canPlay(context) ? play() : pause());
        }
      } catch (e, s) {
        _logContinueError(e, s);
      }
      await EntePip.finishRestore();
    }());
    return true;
  }

  static void _logContinueError(Object e, StackTrace s) {
    _logger.warning(
      "Could not continue the video from picture in picture",
      e,
      s,
    );
  }

  static Future<bool> _openViewer(PipRestore restore) async {
    final file = _file;
    if (file == null ||
        restore.path != _path ||
        !await doesLocalFileExist(file)) {
      _logger.info("Back to video without opening a viewer");
      return false;
    }
    final navigation = AppNavigationService.instance;
    final context = navigation.navigator?.context;
    if (!identical(file, _file) ||
        context == null ||
        !context.mounted ||
        !canPlay(context)) {
      _logger.info("Back to video without opening a viewer");
      return false;
    }
    final resume = (tag: file.tag, restore: restore, speed: _speed);
    _resume = resume;
    Bus.instance.fire(PauseVideoEvent());
    unawaited(
      navigation
          .pushPage(
            DetailPage(DetailPageConfiguration([file], 0, "pip_restore")),
          )
          .whenComplete(() {
            if (_resume == resume) _resume = null;
          }),
    );
    return true;
  }
}
