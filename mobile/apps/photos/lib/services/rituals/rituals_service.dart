import "dart:async";
import "dart:convert";
import "dart:math";

import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/models/file/local_date_time.dart";
import "package:photos/models/rituals/ritual_models.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/device_folders/device_folder_service.dart";
import "package:photos/services/language_service.dart";
import "package:photos/services/notification_service.dart";
import "package:synchronized/synchronized.dart";

class RitualsService {
  static final RitualsService instance = RitualsService._privateConstructor();

  RitualsService._privateConstructor();

  static const _notificationLookaheadDays = 60;
  static const _maxScheduledNotificationsPerRitual = 30;
  final Logger _logger = Logger("RitualsService");
  final ValueNotifier<RitualsState> stateNotifier = ValueNotifier<RitualsState>(
    const RitualsState(),
  );
  static const _ritualsPrefsKey = "gallery.rituals";
  final _lock = Lock();
  Timer? _debounce;
  Timer? _midnight;
  Set<String> _linkedAssets = {};
  StreamSubscription<LocalPhotosUpdatedEvent>? _filesUpdatedSubscription;

  List<Ritual> get rituals {
    final raw = ServiceLocator.instance.prefs.getStringList(_ritualsPrefsKey);
    final result = <Ritual>[];
    for (final value in raw ?? const <String>[]) {
      try {
        final ritual = Ritual.fromJson(
          jsonDecode(value) as Map<String, dynamic>,
        );
        if (ritual.daysOfWeek.length == 7) result.add(ritual);
      } catch (e, s) {
        _logger.warning("Failed to read ritual", e, s);
      }
    }
    return result;
  }

  bool isRitualNotification(String? payload) =>
      payload?.startsWith("ritual_") ?? false;

  Future<void> init() async {
    _filesUpdatedSubscription ??= Bus.instance
        .on<LocalPhotosUpdatedEvent>()
        .listen((event) {
          if (stateNotifier.value.rituals.isEmpty) return;
          if (event.isMetadataUpdate &&
              !event.updatedFiles.any(
                (file) => _linkedAssets.contains(file.localID),
              )) {
            return;
          }
          _debounce?.cancel();
          _debounce = Timer(
            const Duration(seconds: 1),
            () => _lock.synchronized(_refresh),
          );
        });
    await recoverFolderChanges(scheduleAll: true);
  }

  void dispose() {
    _filesUpdatedSubscription?.cancel();
    _filesUpdatedSubscription = null;
    _debounce?.cancel();
    _midnight?.cancel();
  }

  Future<void> saveRitual(Ritual ritual) => _lock.synchronized(() async {
    final items = rituals;
    final index = items.indexWhere((r) => r.id == ritual.id);
    if (index == -1) {
      items.add(ritual);
    } else {
      items[index] = ritual;
    }
    await _persistRituals(items);
    await _refresh(changed: ritual.id);
  });

  Future<void> deleteRitual(String id) => _lock.synchronized(() async {
    await _persistRituals(rituals..removeWhere((r) => r.id == id));
    await _refresh();
  });

  Future<void> recoverFolderChanges({bool scheduleAll = false}) =>
      _lock.synchronized(() async {
        if (_filesUpdatedSubscription == null) return;
        final client = DeviceFoldersClient.instance;
        try {
          final changes = await client.completedFolderChanges();
          if (changes.isNotEmpty) {
            final items = rituals;
            for (final change in changes) {
              _relinkFolder(items, change.from, change.target);
            }
            await _persistRituals(items);
            await client.acknowledgeMoves(changes.map((r) => r.key).toList());
          }
        } catch (e, s) {
          _logger.warning("Failed to recover ritual folder changes", e, s);
        }
        await _refresh(scheduleAll: scheduleAll);
      });

  void _relinkFolder(List<Ritual> items, MediaFolder from, String target) {
    for (var index = items.length - 1; index >= 0; index--) {
      final ritual = items[index];
      final folder = ritual.folder;
      if (folder.volume != from.volume || !folder.path.startsWith(from.path)) {
        continue;
      }
      if (target.isEmpty) {
        items.removeAt(index);
      } else {
        items[index] = ritual.withFolder(
          MediaFolder(
            volume: from.volume,
            path: folder.path.replaceFirst(from.path, target),
          ),
        );
      }
    }
  }

  Future<void> _persistRituals(List<Ritual> rituals) async {
    final encoded = rituals.map((r) => jsonEncode(r.toJson())).toList();
    final saved = await ServiceLocator.instance.prefs.setStringList(
      _ritualsPrefsKey,
      encoded,
    );
    if (!saved) throw StateError("Could not persist rituals");
  }

  Future<void> _refresh({String? changed, bool scheduleAll = false}) async {
    _debounce?.cancel();
    final items = rituals;
    final previous = stateNotifier.value;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = <String, Set<int>>{};
    final linkedAssets = <String>{};
    final completed = <String>{};
    final streaks = <String, int>{};
    for (final ritual in items) {
      final folder = ritual.folder;
      if (!days.containsKey(folder.id)) {
        try {
          final times = await DeviceFolderService.instance.creationTimes(
            folder,
          );
          linkedAssets.addAll(times.keys);
          days[folder.id] = times.values
              .map(wallClockDateTime)
              .map(
                (date) => DateTime(
                  date.year,
                  date.month,
                  date.day,
                ).millisecondsSinceEpoch,
              )
              .toSet();
        } catch (e, s) {
          _logger.warning("Failed to load ritual dates", e, s);
          days[folder.id] = {};
        }
      }
      final keys = days[folder.id]!;
      if (keys.contains(today.millisecondsSinceEpoch)) completed.add(ritual.id);
      streaks[ritual.id] = currentScheduledStreakFromDayKeys(
        keys,
        ritual.daysOfWeek,
        todayMidnight: today,
      );
    }
    _linkedAssets = linkedAssets;
    stateNotifier.value = RitualsState(
      rituals: items,
      streaks: streaks,
      completedToday: completed,
    );
    _midnight?.cancel();
    if (items.isNotEmpty) {
      final tomorrow = DateTime(now.year, now.month, now.day + 1);
      _midnight = Timer(
        tomorrow.difference(now),
        () => _lock.synchronized(() => _refresh(scheduleAll: true)),
      );
    }
    final enabled = items.where((r) => r.remindersEnabled);
    for (final old in previous.rituals) {
      if (old.remindersEnabled && !enabled.any((r) => r.id == old.id)) {
        await _clearReminders(old.id);
      }
    }
    for (final ritual in enabled) {
      final done = completed.contains(ritual.id);
      if (scheduleAll ||
          changed == ritual.id ||
          done != previous.completedToday.contains(ritual.id)) {
        try {
          await _scheduleRitualNotifications(ritual, done);
        } catch (e, s) {
          _logger.warning("Failed to schedule ritual reminders", e, s);
        }
      }
    }
  }

  Future<void> _clearReminders(String id) => NotificationService.instance
      .clearAllScheduledNotifications(containingPayload: id, logLines: false);

  Future<void> _scheduleRitualNotifications(
    Ritual ritual,
    bool skipToday,
  ) async {
    await _clearReminders(ritual.id);
    final now = DateTime.now();
    final baseId = ritual.id.hashCode & 0x7fffffff;
    final l10n = await LanguageService.locals;
    int scheduled = 0;
    for (
      int offset = 0;
      offset < _notificationLookaheadDays &&
          scheduled < _maxScheduledNotificationsPerRitual;
      offset++
    ) {
      final targetDate = DateTime(now.year, now.month, now.day + offset);
      final dayIndex = targetDate.weekday % 7; // Sunday -> 0
      if (!ritual.daysOfWeek[dayIndex]) continue;
      if (offset == 0 && skipToday) {
        continue;
      }
      final scheduledDate = DateTime(
        targetDate.year,
        targetDate.month,
        targetDate.day,
        ritual.timeOfDay.hour,
        ritual.timeOfDay.minute,
      );
      if (scheduledDate.isBefore(now)) {
        continue;
      }
      final success = await NotificationService.instance.scheduleNotification(
        ritual.title,
        message: l10n.ritualNotificationMessage,
        id: (baseId + scheduled) & 0x7fffffff,
        channelID: "ritual_reminders",
        channelName: l10n.ritualsTitle,
        payload: ritual.id,
        dateTime: scheduledDate,
        logSchedule: false,
      );
      if (!success) break;
      scheduled += 1;
    }
  }

  int currentScheduledStreakFromDayKeys(
    Set<int> dayKeys,
    List<bool> daysOfWeek, {
    required DateTime todayMidnight,
  }) {
    if (dayKeys.isEmpty) return 0;
    if (daysOfWeek.length != 7 || !daysOfWeek.contains(true)) return 0;

    final start = _streakStartDateFromDayKeys(dayKeys, todayMidnight);
    int current = 0;
    for (var day = todayMidnight; !day.isBefore(start); day = _prevDay(day)) {
      final dayIndex = day.weekday % 7; // Sunday -> 0
      if (!daysOfWeek[dayIndex]) continue;

      final key = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
      if (dayKeys.contains(key)) {
        current += 1;
        continue;
      }
      if (day == todayMidnight) {
        continue;
      }
      break;
    }
    return current;
  }

  DateTime _streakStartDateFromDayKeys(
    Set<int> dayKeys,
    DateTime todayMidnight,
  ) {
    final minKey = dayKeys.reduce(min);
    final minDay = DateTime.fromMillisecondsSinceEpoch(minKey);
    final start = DateTime(minDay.year, minDay.month, minDay.day);
    return start.isAfter(todayMidnight) ? todayMidnight : start;
  }

  DateTime _prevDay(DateTime day) => DateTime(day.year, day.month, day.day - 1);
}
