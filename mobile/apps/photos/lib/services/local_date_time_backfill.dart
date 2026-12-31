import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/local_photos_updated_event.dart";

Future<void> scheduleLocalDateTimeBackfill() async {
  final logger = Logger("LocalDateTimeBackfill");
  try {
    if (await FilesDB.instance.ordersByLocalDateTime()) return;
    await Future<void>.delayed(const Duration(seconds: 20));
    await FilesDB.instance.backfillLocalDateTimes();
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([], source: "localDateTimeOrder"),
    );
  } catch (e, s) {
    logger.severe("Local datetime backfill failed", e, s);
  }
}
