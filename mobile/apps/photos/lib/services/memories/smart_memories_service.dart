import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:logging/logging.dart";
import "package:photos/locale.dart";
import "package:photos/models/base_location.dart";
import "package:photos/models/file/local_date_time.dart";
import "package:photos/models/memories/memories_cache.dart";
import "package:photos/models/memories/smart_memory.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/language_service.dart";
import "package:photos/services/memories/memories_computer.dart";

class SmartMemoriesService {
  final _logger = Logger("SmartMemoriesService");

  SmartMemoriesService();

  Future<({MemoriesResult current, MemoriesResult next})>
  calcCurrentAndNextSmartMemories(
    DateTime current,
    DateTime next,
    MemoriesCache oldCache, {
    required bool mlEnabled,
  }) async {
    try {
      final TimeLogger t = TimeLogger(
        context: "calcCurrentAndNextSmartMemories",
      );
      final results = await memoriesComputer.computeCurrentAndNext(
        current,
        next,
        oldCache,
        mlEnabled: mlEnabled,
      );
      // Failure is also empty. Let the cache serve existing cards or a
      // temporary fallback without consuming the first indexed refresh.
      if (results.current.failed || results.next.failed) return results;
      final local = await getLocale();
      final languageCode = local?.languageCode ?? "en";
      final s = await LanguageService.locals;
      _logger.info('get locale and S $t');
      final currentResult = await _finalizeMemoriesResult(
        results.current,
        s,
        languageCode,
        t,
      );
      final nextResult = await _finalizeMemoriesResult(
        results.next,
        s,
        languageCode,
        t,
      );
      return (current: currentResult, next: nextResult);
    } catch (e, s) {
      _logger.severe("Error calculating current and next smart memories", e, s);
      return (current: MemoriesResult.failed(), next: MemoriesResult.failed());
    }
  }

  Future<MemoriesResult> _finalizeMemoriesResult(
    MemoriesResult memoriesResult,
    StringsLocalizations s,
    String languageCode,
    TimeLogger t,
  ) async {
    if (memoriesResult.isEmpty) {
      return MemoriesResult(await calcSimpleMemories(), <BaseLocation>[]);
    }
    for (final memory in memoriesResult.memories) {
      memory.title = memory.createTitle(s, languageCode);
    }
    _logger.info('titles created for all memories $t');
    return memoriesResult;
  }

  Future<List<SmartMemory>> calcSimpleMemories() async {
    final memories = await memoriesComputer.computeSimple();
    final local = await getLocale();
    final languageCode = local?.languageCode ?? "en";
    final s = await LanguageService.locals;
    _logger.info('get locale and S');
    for (final memory in memories) {
      memory.title = memory.createTitle(s, languageCode);
    }
    return memories;
  }

  static Future<String> getDateFormattedLocale({
    required int localDateTime,
  }) async {
    final locale = await getLocale();

    return getDateFormatted(
      localDateTime: localDateTime,
      languageCode: locale!.languageCode,
    );
  }

  static String getDateFormatted({
    required int localDateTime,
    BuildContext? context,
    String? languageCode,
  }) {
    return DateFormat.yMMMd(
      context != null
          ? Localizations.localeOf(context).languageCode
          : languageCode ?? "en",
    ).format(wallClockDateTime(localDateTime));
  }
}
