import "dart:io";

import "package:logging/logging.dart";
import "package:photos/utils/bg_task_utils.dart";

class BackgroundTasks {
  static final _logger = Logger("BackgroundTasks");
  static Future<void> _configuration = Future.value();
  static bool _configured = false;

  static Future<void> configure() {
    final next = _configuration.then((_) => _configure());
    _configuration = next.catchError((Object error, StackTrace stack) {
      _logger.warning("Background configuration failed", error, stack);
    });
    return next;
  }

  static Future<void> _configure() async {
    if (!_configured) {
      await BgTaskUtils.configureWorkmanager();
      _configured = true;
    } else if (Platform.isIOS) {
      await BgTaskUtils.ensureIOSProcessingTaskScheduled();
    }
  }
}
