import "package:logging/logging.dart";
import 'package:photos/events/event.dart';

class SyncStatusUpdate extends Event {
  static final _logger = Logger("SyncStatusUpdate");

  final SyncStatus status;
  @override
  final String reason;
  final Error? error;
  late int timestamp;

  SyncStatusUpdate(this.status, {this.reason = "", this.error}) {
    _logger.info("Creating sync status: " + status.toString());
    timestamp = DateTime.now().microsecondsSinceEpoch;
  }
}

enum SyncStatus {
  startedFirstGalleryImport,
  completedFirstGalleryImport,
  completedBackup,
  error,
}
