import "package:photos/src/rust/api/metadata_api.dart" show photoLocalTime;

const _dateTimeRangeMicros = 8640000000000000000;

int localDateTimeOf(int creationTime, String? dateTime) => dateTime == null
    ? phoneWallClock(creationTime)
    : photoLocalTime(
        creationTime: creationTime,
        localDateTime: dateTime,
        utcOffsetSeconds: utcOffsetSeconds(creationTime),
      );

int utcOffsetSeconds(int instant) {
  if (instant < -_dateTimeRangeMicros || instant > _dateTimeRangeMicros) {
    return 0;
  }
  return DateTime.fromMicrosecondsSinceEpoch(instant).timeZoneOffset.inSeconds;
}

int phoneWallClock(int instant) =>
    instant + utcOffsetSeconds(instant) * Duration.microsecondsPerSecond;

DateTime wallClockDateTime(int wallClock) =>
    DateTime.fromMicrosecondsSinceEpoch(wallClock, isUtc: true);

DateTime wallClockNow() =>
    wallClockDateTime(phoneWallClock(DateTime.now().microsecondsSinceEpoch));
