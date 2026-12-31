import "dart:async";
import "dart:convert";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/magic_cache_updated_event.dart";
import "package:photos/events/tab_changed_event.dart";
import "package:photos/main.dart" show isIOSBackgroundRefresh, isProcessBg;
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/home_tab.dart";
import "package:photos/models/ml/discover/prompt.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/services/machine_learning/semantic_search/semantic_search_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/ui/viewer/search/result/magic_result_screen.dart";
import "package:photos/utils/cache_util.dart";
import "package:photos/utils/file_sort_util.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:synchronized/synchronized.dart";

class MagicCache {
  final String title;
  final List<int> fileLocalIntIDs;

  MagicCache(this.title, this.fileLocalIntIDs);

  factory MagicCache.fromJson(Map<String, dynamic> json) {
    return MagicCache(
      json['title'],
      List<int>.from(json['fileLocalIntIDs'] ?? const []),
    );
  }
  Map<String, dynamic> toJson() {
    return {'title': title, 'fileLocalIntIDs': fileLocalIntIDs};
  }

  static String encodeListToJson(List<MagicCache> magicCaches) {
    final jsonList = magicCaches.map((cache) => cache.toJson()).toList();
    return jsonEncode(jsonList);
  }

  static List<MagicCache> decodeJsonToList(String jsonString) {
    final jsonList = jsonDecode(jsonString) as List;
    return jsonList.map((json) => MagicCache.fromJson(json)).toList();
  }
}

String getLocalizedTitle(BuildContext context, String title) {
  return getLocalizedTitleForL10n(context.strings, title);
}

String getLocalizedTitleForL10n(StringsLocalizations l10n, String title) {
  switch (title) {
    case 'Identity':
      return l10n.discover_identity;
    case 'Screenshots':
      return l10n.discover_screenshots;
    case 'QR Codes':
      return l10n.discover_qr_codes;
    case 'Receipts':
      return l10n.discover_receipts;
    case 'Notes':
      return l10n.discover_notes;
    case 'Memes':
      return l10n.discover_memes;
    case 'Visiting Cards':
      return l10n.discover_visiting_cards;
    case 'Babies':
      return l10n.discover_babies;
    case 'Pets':
      return l10n.discover_pets;
    case 'Selfies':
      return l10n.discover_selfies;
    case 'Wallpapers':
      return l10n.discover_wallpapers;
    case 'Food':
      return l10n.discover_food;
    case 'Celebrations':
      return l10n.discover_celebrations;
    case 'Sunset':
      return l10n.discover_sunset;
    case 'Hills':
      return l10n.discover_hills;
    case 'Greenery':
      return l10n.discover_greenery;
    default:
      return title;
  }
}

GenericSearchResult? toGenericSearchResult(
  BuildContext context,
  Prompt prompt,
  List<EnteFile> enteFilesInMagicCache,
  Map<String, int> fileIdToPositionMap,
) {
  if (enteFilesInMagicCache.isEmpty) {
    return null;
  }
  final String title = getLocalizedTitle(context, prompt.title);
  return GenericSearchResult(
    ResultType.magic,
    title,
    enteFilesInMagicCache,
    params: {
      "enableGrouping": prompt.recentFirst,
      "fileIdToPosMap": fileIdToPositionMap,
    },
    onResultTap: (ctx) {
      routeToPage(
        ctx,
        MagicResultScreen(
          enteFilesInMagicCache,
          name: title,
          enableGrouping: prompt.recentFirst,
          fileIdToPosMap: fileIdToPositionMap,
          heroTag: GenericSearchResult(
            ResultType.magic,
            title,
            enteFilesInMagicCache,
          ).heroTag(),
        ),
        useFadeTransition: true,
      );
    },
  );
}

class MagicCacheService {
  static const _lastMagicCacheUpdateKey =
      "last_magic_cache_update_time_offline";
  static const _lastBackgroundUpdateKey =
      "last_magic_cache_background_update_time_offline";
  static const _kPromptsAssetPath = "assets/discover.json";
  static const _kBackgroundUpdateDebounce = Duration(minutes: 5);

  final SharedPreferences _prefs;
  late final Logger _logger = Logger((MagicCacheService).toString());

  Future<List<MagicCache>>? _magicCacheFuture;
  Future<List<Prompt>>? _promptFuture;
  bool _updatePending = false;
  final _cacheWriteLock = Lock();
  int _cacheGeneration = 0;
  Timer? _backgroundUpdateTimer;

  MagicCacheService(this._prefs) {
    _logger.info("MagicCacheService constructor");
    Bus.instance.on<TabChangedEvent>().listen((event) {
      if (event.source == TabChangedEventSource.pageView &&
          event.selectedIndex == searchTabIndex) {
        unawaited(_runPendingUpdate());
      }
    });
  }

  int get lastMagicCacheUpdateTime {
    return _prefs.getInt(_lastMagicCacheUpdateKey) ?? 0;
  }

  bool changedSince(int timeInMicroseconds) =>
      (_prefs.getInt(_lastBackgroundUpdateKey) ?? 0) > timeInMicroseconds;

  bool get enableDiscover => hasGrantedMLConsent;

  void queueUpdate() => _updatePending = true;

  void _scheduleBackgroundUpdate() {
    _backgroundUpdateTimer?.cancel();
    _backgroundUpdateTimer = Timer(_kBackgroundUpdateDebounce, () {
      _backgroundUpdateTimer = null;
      unawaited(_runPendingUpdate());
    });
  }

  bool get _needsUpdate =>
      _updatePending ||
      lastMagicCacheUpdateTime <
          DateTime.now()
              .subtract(const Duration(hours: 12))
              .millisecondsSinceEpoch;

  // Tab and timer updates run outside the ML loop. They must not publish
  // stale matches over another engine's edit invalidations.
  Future<void> _runPendingUpdate() async {
    if (isIOSBackgroundRefresh || !enableDiscover || !_needsUpdate) return;
    final attempt = await MlProcessLock.instance.tryRunExclusive(
      MlOperation.discover,
      updateCache,
      background: isProcessBg,
    );
    if (attempt != MlLockAttempt.ran) _scheduleBackgroundUpdate();
  }

  Future<String> _getCachePath() async =>
      "${(await getApplicationSupportDirectory()).path}/cache/magic_cache_offline";

  // The ML loop already holds the process lock.
  Future<void> updateCache({bool forced = false}) async {
    if (isIOSBackgroundRefresh || !enableDiscover) return;
    if (!forced && !_needsUpdate) return;
    _backgroundUpdateTimer?.cancel();
    _backgroundUpdateTimer = null;
    _updatePending = false;
    try {
      final EnteWatch? w = kDebugMode ? EnteWatch("magicCacheWatch") : null;
      w?.start();
      final magicPromptsData = await getPrompts();
      w?.log("loadedPrompts");
      final List<MagicCache> magicCaches = await _nonEmptyMagicResults(
        magicPromptsData,
      );
      w?.log("resultComputed");
      await _cacheWriteLock.synchronized(() async {
        if (!enableDiscover) return;
        await _write(magicCaches);
        await _prefs.setInt(
          _lastMagicCacheUpdateKey,
          DateTime.now().millisecondsSinceEpoch,
        );
        await _publishUpdate(magicCaches);
      });
      w?.logAndReset('done');
    } catch (e, s) {
      queueUpdate();
      if (!forced) _scheduleBackgroundUpdate();
      _logger.info("Error updating magic cache", e, s);
    }
  }

  // Read lazily on the next request, including after Discover is re-enabled.
  Future<void> refreshCache() => _cacheWriteLock.synchronized(() {
    _cacheGeneration++;
    _magicCacheFuture = null;
    Bus.instance.fire(MagicCacheUpdatedEvent());
  });

  Future<List<Prompt>> getPrompts() async {
    final load = _promptFuture ??= _readPromptsFromAssets();
    try {
      return await load;
    } catch (_) {
      if (identical(load, _promptFuture)) _promptFuture = null;
      rethrow;
    }
  }

  Future<List<MagicCache>> getMagicCache() async {
    if (!enableDiscover) return [];
    final load = _magicCacheFuture ??= _readResultFromDisk();
    try {
      final result = await load;
      return enableDiscover && identical(load, _magicCacheFuture) ? result : [];
    } catch (_) {
      if (identical(load, _magicCacheFuture)) _magicCacheFuture = null;
      rethrow;
    }
  }

  Future<List<Prompt>> _readPromptsFromAssets() async {
    final String contents = await rootBundle.loadString(_kPromptsAssetPath);
    final Map<String, dynamic> promptsJson = jsonDecode(contents);
    final List<dynamic> promptData = promptsJson['prompts'];
    return promptData
        .map<Prompt>((jsonItem) => Prompt.fromJson(jsonItem))
        .toList();
  }

  Future<List<MagicCache>> _readResultFromDisk() async {
    _logger.info("Reading magic cache result from disk");
    final cache = await decodeJsonFile<List<MagicCache>>(
      await _getCachePath(),
      MagicCache.decodeJsonToList,
    );
    if (cache == null) queueUpdate();
    return cache ?? [];
  }

  // Retire cached matches before the ML queue acknowledges the edit. The
  // indexing run might stop before it can rebuild Discover.
  Future<void> removeEditedFiles(List<int> ids) =>
      _cacheWriteLock.synchronized(() async {
        final edited = ids.toSet();
        final caches = await _readResultFromDisk();
        if (caches.any((cache) => cache.fileLocalIntIDs.any(edited.contains))) {
          for (final cache in caches) {
            cache.fileLocalIntIDs.removeWhere(edited.contains);
          }
          await _write(caches);
        }
        // The foreground engine can still have matches even on a disk miss.
        await _publishUpdate(caches);
      });

  Future<void> _write(List<MagicCache> caches) async {
    await writeToJsonFile<List<MagicCache>>(
      await _getCachePath(),
      caches,
      MagicCache.encodeListToJson,
    );
  }

  Future<void> _publishUpdate(List<MagicCache> caches) async {
    // Only a worker's rebuild or prune needs to be replayed on resume.
    if (isProcessBg) {
      await _prefs.setInt(
        _lastBackgroundUpdateKey,
        DateTime.now().microsecondsSinceEpoch,
      );
    }
    _publish(caches);
  }

  void _publish(List<MagicCache> caches) {
    _cacheGeneration++;
    _magicCacheFuture = Future.value(caches);
    Bus.instance.fire(MagicCacheUpdatedEvent());
  }

  Future<List<GenericSearchResult>> getMagicGenericSearchResult(
    BuildContext context, {
    int? limit,
  }) async {
    if (limit != null && limit <= 0) return [];
    try {
      final EnteWatch? w = kDebugMode
          ? EnteWatch("magicGenericSearchResult")
          : null;
      w?.start();
      final generation = _cacheGeneration;
      final magicCaches = await getMagicCache();
      if (magicCaches.isEmpty) return [];
      w?.log("cacheFound");
      final prompts = await getPrompts();
      final List<GenericSearchResult> genericSearchResults = [];
      final cacheByTitle = {
        for (final cache in magicCaches) cache.title: cache,
      };
      final files = await SearchService.instance.getSemanticMatches(
        magicCaches.expand((cache) => cache.fileLocalIntIDs),
      );
      if (!context.mounted ||
          !enableDiscover ||
          files.isEmpty ||
          generation != _cacheGeneration) {
        return [];
      }
      for (final p in prompts) {
        final ids = cacheByTitle[p.title]?.fileLocalIntIDs;
        if (ids == null || ids.isEmpty) continue;
        final filesForPrompt = <EnteFile>[];
        final fileIdToPosMap = <String, int>{};
        for (final id in ids) {
          final file = files[id];
          if (file == null || (file.isVideo && !p.showVideo)) continue;
          fileIdToPosMap[file.localID!] = filesForPrompt.length;
          filesForPrompt.add(file);
        }
        if (p.recentFirst) sortFilesByGalleryTime(filesForPrompt);
        final genericSearchResult = toGenericSearchResult(
          context,
          p,
          filesForPrompt,
          fileIdToPosMap,
        );
        if (genericSearchResult != null) {
          genericSearchResults.add(genericSearchResult);
          if (genericSearchResults.length == limit) break;
        }
      }
      w?.logAndReset("done");
      return genericSearchResults;
    } catch (e, s) {
      _logger.info("Error getting magic generic search result", e, s);
      return [];
    }
  }

  Future<List<MagicCache>> _nonEmptyMagicResults(
    List<Prompt> magicPromptsData,
  ) async {
    final TimeLogger t = TimeLogger();
    final results = <MagicCache>[];
    final List<int> matchCount = [];
    final Map<String, double> queryToScore = {};
    for (Prompt prompt in magicPromptsData) {
      queryToScore[prompt.query] = prompt.minScore;
    }
    final clipResults = await SemanticSearchService.instance
        .getMatchingFileIDsForCommonQueries(queryToScore);
    for (Prompt prompt in magicPromptsData) {
      final List<int> matchedIds = clipResults[prompt.query] ?? [];
      if (matchedIds.isNotEmpty) {
        results.add(MagicCache(prompt.title, matchedIds));
      }
      matchCount.add(matchedIds.length);
    }
    _logger.info('magic result count $matchCount $t');
    return results;
  }
}
