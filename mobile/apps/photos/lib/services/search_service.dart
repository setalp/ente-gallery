import "dart:async";
import "dart:math";

import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show mapEquals;
import "package:flutter/material.dart";
import 'package:logging/logging.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/data/holidays.dart';
import 'package:photos/data/months.dart';
import 'package:photos/db/device_files_db.dart';
import 'package:photos/db/files_db.dart';
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/file_load_result.dart';
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location_tag/location_tag.dart";
import "package:photos/models/ml/face/person.dart";
import 'package:photos/models/search/device_album_search_result.dart';
import 'package:photos/models/search/generic_search_result.dart';
import "package:photos/models/search/search_constants.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/date_parse_service.dart";
import "package:photos/services/device_folders/device_folder_service.dart";
import "package:photos/services/location_service.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import 'package:photos/services/machine_learning/semantic_search/semantic_search_service.dart';
import "package:photos/src/rust/api/calendar_api.dart" show calendarRanges;
import "package:photos/ui/viewer/location/location_screen.dart";
import "package:photos/ui/viewer/people/cluster_page.dart";
import "package:photos/ui/viewer/people/people_page.dart";
import "package:photos/ui/viewer/people/person_face_widget.dart";
import "package:photos/ui/viewer/search/result/magic_result_screen.dart";
import "package:photos/utils/device_info.dart";
import "package:photos/utils/file_sort_util.dart";
import "package:photos/utils/people_sort_util.dart";

class SearchService {
  final FilesDB _db;
  Future<List<EnteFile>>? _cachedFilesForSearch;
  Map<int?, EnteFile>? _pendingMetadata;
  final _logger = Logger((SearchService).toString());
  Future<List<DeviceCollection>>? _cachedDeviceFolders;
  static const _maximumResultsLimit = 20;
  late final mlDataDB = MLDataDB.instance;
  StreamSubscription<LocalPhotosUpdatedEvent>? _localPhotosUpdatedSubscription;

  SearchService(this._db);

  static final SearchService instance = SearchService(FilesDB.instance);

  void init() {
    _localPhotosUpdatedSubscription?.cancel();
    _localPhotosUpdatedSubscription = Bus.instance
        .on<LocalPhotosUpdatedEvent>()
        .listen((event) {
          if (!event.isMetadataUpdate) {
            invalidateFileCaches();
            return;
          }
          // EXIF writes only update existing rows. Fold batches into the
          // in-flight snapshot so all concurrent consumers share one read.
          final pending = _pendingMetadata;
          if (pending == null) {
            _cachedFilesForSearch = null;
          } else {
            for (final file in event.updatedFiles) {
              pending[file.generatedID] = file;
            }
          }
          if (event.affectsFolderCovers) _cachedDeviceFolders = null;
        });
  }

  void invalidateFileCaches() {
    _pendingMetadata = null;
    _cachedFilesForSearch = null;
    _cachedDeviceFolders = null;
  }

  // Refresh without rerunning the search or changing relevance order.
  Stream<LocalPhotosUpdatedEvent> resultUpdates(
    List<EnteFile> files, {
    List<EnteFile>? original,
    bool sortOnTime = true,
    bool semantic = false,
    Map<String, int>? relevance,
  }) {
    final events = Bus.instance.on<LocalPhotosUpdatedEvent>();
    return events
        .asyncExpand((event) async* {
          if (files.isEmpty || event is LocalPhotosAddedEvent) return;
          if (event.isRemoval) {
            yield event;
            return;
          }
          final background = event.type == EventType.backgroundSync;
          var rows = event.updatedFiles;
          if (!event.isMetadataUpdate) {
            final changed = rows.map((file) => file.localID).nonNulls.toSet();
            final ids = files.map((file) => file.localID).nonNulls;
            final affected = (background ? ids : ids.where(changed.contains))
                .toList();
            if (affected.isEmpty) return;
            try {
              rows = await _db.getLocalFiles(affected);
            } catch (error, stack) {
              _logger.warning(
                "Could not revalidate search results",
                error,
                stack,
              );
              return;
            }
          }
          // An Android ID may now point to a different gallery row.
          final current = {for (final file in rows) file.generatedID: file};
          final missing = <EnteFile>[];
          var updated = false;
          var timeChanged = false;
          for (final list in [files, ?original]) {
            for (final (i, file) in list.indexed) {
              if (file.generatedID == null) continue;
              if (current[file.generatedID] case final replacement?) {
                // EXIF batches may finish after a newer edit was imported.
                if (file.cacheKey() != replacement.cacheKey()) {
                  if (event.isMetadataUpdate) continue;
                  if (semantic && !file.hasSameContentRevision(replacement)) {
                    if (identical(list, files)) missing.add(file);
                    continue;
                  }
                }
                timeChanged |=
                    file.creationTime != replacement.creationTime ||
                    file.localDateTime != replacement.localDateTime ||
                    file.modificationTime != replacement.modificationTime;
                list[i] = replacement;
                updated = true;
              } else if (background && identical(list, files)) {
                missing.add(file);
              }
            }
          }
          if (sortOnTime && timeChanged) {
            if (semantic) relevance ??= relevanceOrder(original ?? files);
            sortFilesByGalleryTime(
              files,
              tieBreakByID: !semantic,
              relevance: relevance,
            );
          }
          if (missing.isNotEmpty) {
            yield LocalPhotosUpdatedEvent(
              missing,
              type: EventType.deletedFromDevice,
              source: event.source,
            );
          } else if (updated) {
            yield event;
          }
        })
        .where((event) {
          if (!event.isRemoval) return true;
          if (!event.removeUnavailableFiles(files)) return false;
          if (original != null) event.removeUnavailableFiles(original);
          return true;
        });
  }

  Future<List<EnteFile>> getAllFilesForSearch() =>
      _cachedFilesForSearch ??= _readFilesForSearch();

  Future<List<EnteFile>> _readFilesForSearch() async {
    final pending = _pendingMetadata = <int?, EnteFile>{};
    final List<EnteFile> files;
    try {
      files = await _db.getAllFilesFromDB();
    } catch (_) {
      if (!identical(pending, _pendingMetadata)) return getAllFilesForSearch();
      _pendingMetadata = null;
      _cachedFilesForSearch = null;
      rethrow;
    }
    // An import or worker handoff invalidated this read while it was in flight.
    if (!identical(pending, _pendingMetadata)) return getAllFilesForSearch();
    _pendingMetadata = null;
    if (pending.isEmpty) return files;
    _cachedFilesForSearch = null;
    var timeChanged = false;
    for (final (i, file) in files.indexed) {
      final updated = pending[file.generatedID];
      if (file.generatedID == null ||
          updated == null ||
          updated.cacheKey() != file.cacheKey()) {
        continue;
      }
      timeChanged |= updated.galleryWallClock != file.galleryWallClock;
      files[i] = updated;
    }
    if (timeChanged) sortFilesByGalleryTime(files, tieBreakByID: true);
    return files;
  }

  // Search can stay enabled while indexing is paused or models are missing.
  Future<Map<int, EnteFile>> getSemanticMatches(Iterable<int> ids) async {
    final matches = await getFilesForLocalIntIds(ids);
    await _removePendingMatches(matches);
    return matches;
  }

  Future<void> _removePendingMatches<T>(Map<int, T> matches) async {
    final pending = await _db.pendingEditIds(matches.keys);
    for (final id in pending) {
      matches.remove(id);
    }
  }

  Future<Map<int, EnteFile>> getFilesForLocalIntIds(
    Iterable<int> fileIds, {
    int? start,
    int? end,
    bool? asc,
  }) async {
    final keys = OfflineFilesDB.instance;
    var mapping = await keys.getLocalIdsForIntIds(fileIds);
    while (mapping.isNotEmpty) {
      final files = await _db.getLocalFiles(
        mapping.values.toList(),
        dedupeByLocalID: true,
        creationStartTime: start,
        creationEndTime: end,
        asc: asc,
      );
      // The key map and gallery are separate databases. A verified move
      // transfers the key, while a reused MediaStore ID gets a new one.
      final current = await keys.getLocalIdsForIntIds(mapping.keys);
      if (mapEquals(mapping, current)) {
        final ids = mapping.map((key, local) => MapEntry(local, key));
        return {for (final file in files) ids[file.localID]!: file};
      }
      mapping = current;
    }
    return {};
  }

  Future<List<EnteFile>> _getFilesForCalendarDate({
    int? year,
    int? month,
    int? day,
  }) async {
    final files = await getAllFilesForSearch();
    if (files.isEmpty) {
      return [];
    }
    final ranges = calendarRanges(
      oldestYear: files.last.galleryDateTime.year,
      newestYear: files.first.galleryDateTime.year,
      year: year,
      month: month,
      day: day,
    );
    final matchedFiles = <EnteFile>[];
    for (final (start, end) in ranges.reversed) {
      final firstIndex = _firstFileCreatedBefore(files, end);
      final endIndex = _firstFileCreatedBefore(files, start);
      matchedFiles.addAll(files.getRange(firstIndex, endIndex));
    }
    return matchedFiles;
  }

  int _firstFileCreatedBefore(List<EnteFile> files, int timestamp) {
    var low = 0;
    var high = files.length;
    while (low < high) {
      final middle = low + ((high - low) >> 1);
      if (files[middle].galleryWallClock >= timestamp) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  Future<bool> hasAnyFilesForSearch() async {
    if (_cachedFilesForSearch != null) {
      return (await getAllFilesForSearch()).isNotEmpty;
    }

    return _db.hasAnyFile();
  }

  Future<List<GenericSearchResult>> getLocalFileIDsSearchResults(
    String query,
    Set<String> localFileIDs,
  ) async {
    if (localFileIDs.isEmpty) {
      return [];
    }

    try {
      final files = (await getAllFilesForSearch())
          .where((file) => localFileIDs.contains(file.localID))
          .toList();
      if (files.isEmpty) {
        return [];
      }

      return [GenericSearchResult(ResultType.file, query.trim(), files)];
    } catch (e, s) {
      _logger.severe("Failed to search by local file IDs", e, s);
      return [];
    }
  }

  void clearCache() {
    invalidateFileCaches();
    unawaited(memoriesCacheService.clearMemoriesCache());
  }

  Future<List<DeviceAlbumSearchResult>> getDeviceCollectionSearchResults(
    String query,
  ) async {
    try {
      final folders = supportsDeviceFolders
          ? await (_cachedDeviceFolders ??= DeviceFolderService.instance
                .list()
                .then(
                  (folders) =>
                      folders.map(DeviceCollection.fromFolder).toList(),
                ))
          : await _db.getDeviceCollections(includeCoverThumbnail: true);
      final normalized = query.toLowerCase();
      return folders
          .where((folder) => folder.matchesQuery(normalized))
          .take(_maximumResultsLimit)
          .map(DeviceAlbumSearchResult.new)
          .toList();
    } catch (e) {
      _cachedDeviceFolders = null;
      _logger.severe("error getting deviceCollectionSearchResults", e);
      return [];
    }
  }

  Future<List<GenericSearchResult>> getYearSearchResults(
    String yearFromQuery,
  ) async {
    final filesInYear = await _getFilesForCalendarDate(
      year: int.parse(yearFromQuery),
    );
    return [
      if (filesInYear.isNotEmpty)
        GenericSearchResult(ResultType.year, yearFromQuery, filesInYear),
    ];
  }

  Future<List<GenericSearchResult>> getMagicSectionResults(
    BuildContext context, {
    int? limit,
  }) async {
    if (!hasGrantedMLConsent) return [];
    return magicCacheService.getMagicGenericSearchResult(context, limit: limit);
  }

  Future<List<GenericSearchResult>> getMonthSearchResults(
    BuildContext context,
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    final matchingMonths = _getMatchingMonths(context, query).toList();
    for (final month in matchingMonths) {
      final matchedFiles = await _getFilesForCalendarDate(
        month: month.monthNumber,
      );
      if (matchedFiles.isNotEmpty) {
        searchResults.add(
          GenericSearchResult(ResultType.month, month.name, matchedFiles),
        );
      }
    }
    return searchResults;
  }

  Future<List<GenericSearchResult>> getHolidaySearchResults(
    BuildContext context,
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    if (query.isEmpty) {
      return searchResults;
    }
    final holidays = getHolidays(context);

    for (var holiday in holidays) {
      if (holiday.name.toLowerCase().contains(query.toLowerCase())) {
        final matchedFiles = await _getFilesForCalendarDate(
          month: holiday.month,
          day: holiday.day,
        );
        if (matchedFiles.isNotEmpty) {
          searchResults.add(
            GenericSearchResult(ResultType.event, holiday.name, matchedFiles),
          );
        }
      }
    }
    return searchResults;
  }

  String _fileExtension(String fileName) {
    final extensionSeparatorIndex = fileName.lastIndexOf(".");
    if (extensionSeparatorIndex < 0 ||
        extensionSeparatorIndex == fileName.length - 1) {
      return "";
    }
    return fileName.substring(extensionSeparatorIndex + 1).toUpperCase();
  }

  Future<GenericSearchResult> getFileTypeResult({
    required FileType fileType,
    required String typeName,
  }) async {
    final allFiles = await getAllFilesForSearch();
    final matchedFiles = allFiles.where((e) => e.fileType == fileType).toList();
    return GenericSearchResult(ResultType.fileType, typeName, matchedFiles);
  }

  Future<GenericSearchResult> getFileExtensionResult({
    required String extension,
    required String extensionName,
  }) async {
    final normalizedExtension = extension.startsWith(".")
        ? extension.substring(1).toUpperCase()
        : extension.toUpperCase();
    final allFiles = await getAllFilesForSearch();
    final matchedFiles = allFiles
        .where(
          (file) => _fileExtension(file.displayName) == normalizedExtension,
        )
        .toList();
    return GenericSearchResult(
      ResultType.fileExtension,
      extensionName,
      matchedFiles,
    );
  }

  Future<List<GenericSearchResult>> getFileTypeResults(
    BuildContext context,
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    final List<EnteFile> allFiles = await getAllFilesForSearch();
    for (var fileType in FileType.values) {
      if (!context.mounted) return const [];
      final String fileTypeString = getHumanReadableString(context, fileType);
      if (fileTypeString.toLowerCase().startsWith(query.toLowerCase())) {
        final matchedFiles = allFiles
            .where((e) => e.fileType == fileType)
            .toList();
        if (matchedFiles.isNotEmpty) {
          searchResults.add(
            GenericSearchResult(
              ResultType.fileType,
              fileTypeString,
              matchedFiles,
            ),
          );
        }
      }
    }
    return searchResults;
  }

  Future<List<GenericSearchResult>> getAllFileTypesAndExtensionsResults(
    BuildContext context,
    int? limit,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    final List<EnteFile> allFiles = await getAllFilesForSearch();
    final fileTypesAndMatchingFiles = <FileType, List<EnteFile>>{};
    final extensionsAndMatchingFiles = <String, List<EnteFile>>{};
    try {
      for (EnteFile file in allFiles) {
        if (!fileTypesAndMatchingFiles.containsKey(file.fileType)) {
          fileTypesAndMatchingFiles[file.fileType] = <EnteFile>[];
        }
        fileTypesAndMatchingFiles[file.fileType]!.add(file);

        final ext = _fileExtension(file.displayName);

        if (ext != "") {
          if (!extensionsAndMatchingFiles.containsKey(ext)) {
            extensionsAndMatchingFiles[ext] = <EnteFile>[];
          }
          extensionsAndMatchingFiles[ext]!.add(file);
        }
      }

      fileTypesAndMatchingFiles.forEach((key, value) {
        final name = getHumanReadableString(context, key);
        searchResults.add(
          GenericSearchResult(ResultType.fileType, name, value),
        );
      });

      extensionsAndMatchingFiles.forEach((key, value) {
        searchResults.add(
          GenericSearchResult(ResultType.fileExtension, key + "s", value),
        );
      });

      if (limit != null) {
        return searchResults.sublist(0, min(limit, searchResults.length));
      } else {
        return searchResults;
      }
    } catch (e) {
      _logger.severe("Error getting allFileTypesAndExtensionsResults", e);
      return [];
    }
  }

  Future<List<GenericSearchResult>> getCaptionAndNameResults(
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    if (query.isEmpty) {
      return searchResults;
    }
    final RegExp pattern = RegExp(query, caseSensitive: false);
    final List<EnteFile> allFiles = await getAllFilesForSearch();
    final List<EnteFile> captionMatch = <EnteFile>[];
    final List<EnteFile> displayNameMatch = <EnteFile>[];
    final Map<String, List<EnteFile>> cameraMakeToFiles = {};
    final Map<String, List<EnteFile>> cameraModelToFiles = {};
    for (EnteFile eachFile in allFiles) {
      if (eachFile.caption != null && pattern.hasMatch(eachFile.caption!)) {
        captionMatch.add(eachFile);
      }
      if (pattern.hasMatch(eachFile.displayName)) {
        displayNameMatch.add(eachFile);
      }
      final cameraMake = eachFile.cameraMake;
      if (cameraMake != null && pattern.hasMatch(cameraMake)) {
        cameraMakeToFiles.putIfAbsent(cameraMake, () => []).add(eachFile);
      }
      final cameraModel = eachFile.cameraModel;
      if (cameraModel != null && pattern.hasMatch(cameraModel)) {
        cameraModelToFiles.putIfAbsent(cameraModel, () => []).add(eachFile);
      }
    }
    if (captionMatch.isNotEmpty) {
      searchResults.add(
        GenericSearchResult(ResultType.fileCaption, query, captionMatch),
      );
    }
    if (displayNameMatch.isNotEmpty) {
      searchResults.add(
        GenericSearchResult(ResultType.file, query, displayNameMatch),
      );
    }
    if (cameraMakeToFiles.isNotEmpty) {
      for (final entry in cameraMakeToFiles.entries) {
        searchResults.add(
          GenericSearchResult(ResultType.cameraMake, entry.key, entry.value),
        );
      }
    }
    if (cameraModelToFiles.isNotEmpty) {
      for (final entry in cameraModelToFiles.entries) {
        searchResults.add(
          GenericSearchResult(ResultType.cameraModel, entry.key, entry.value),
        );
      }
    }
    return searchResults;
  }

  Future<List<GenericSearchResult>> getFileExtensionResults(
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    if (!query.startsWith(".")) {
      return searchResults;
    }

    final List<EnteFile> allFiles = await getAllFilesForSearch();
    final Map<String, List<EnteFile>> resultMap = <String, List<EnteFile>>{};

    for (EnteFile eachFile in allFiles) {
      final String fileName = eachFile.displayName;
      if (fileName.contains(query)) {
        final String exnType = _fileExtension(fileName);
        if (exnType.isEmpty) {
          continue;
        }
        if (!resultMap.containsKey(exnType)) {
          resultMap[exnType] = <EnteFile>[];
        }
        resultMap[exnType]!.add(eachFile);
      }
    }
    for (MapEntry<String, List<EnteFile>> entry in resultMap.entries) {
      searchResults.add(
        GenericSearchResult(
          ResultType.fileExtension,
          entry.key.toUpperCase(),
          entry.value,
        ),
      );
    }
    return searchResults;
  }

  Future<List<String>> getTopTwoFaces() async {
    final searchFilter = await SectionType.face
        .getData(null)
        .then(
          (value) => (value as List<GenericSearchResult>).where(
            (element) => (element.params[kPersonParamID] as String?) != null,
          ),
        );

    return searchFilter
        .take(2)
        .map((e) => e.params[kPersonParamID] as String)
        .toList();
  }

  Future<List<GenericSearchResult>> getLocationResults(
    BuildContext context,
    String query,
  ) async {
    final locationTagEntities = await locationService.getLocationTags();
    final Map<LocalEntity<LocationTag>, List<EnteFile>> result = {};
    final normalizedQuery = query.toLowerCase();
    if (!context.mounted) return const [];
    final locale = Localizations.localeOf(context).toLanguageTag();
    final noLocationName = context.strings.noLocation;
    if (!context.mounted) return const [];
    final noLocationTagName = context.strings.noLocationTag;
    final normalizedNoLocationName = noLocationName.toLowerCase();
    final normalizedNoLocationTagName = noLocationTagName.toLowerCase();
    final disambiguationPrefixLength = min(
      normalizedNoLocationName.length,
      normalizedNoLocationTagName.length,
    );
    var sharedPrefixLength = 0;
    while (sharedPrefixLength < disambiguationPrefixLength &&
        normalizedNoLocationName.codeUnitAt(sharedPrefixLength) ==
            normalizedNoLocationTagName.codeUnitAt(sharedPrefixLength)) {
      sharedPrefixLength++;
    }
    final bool showNoLocation =
        normalizedQuery.length > 2 &&
        normalizedNoLocationName.startsWith(normalizedQuery);
    final bool showNoLocationTag =
        normalizedQuery.length > sharedPrefixLength &&
        normalizedNoLocationTagName.startsWith(normalizedQuery);

    final List<GenericSearchResult> searchResults = [];

    for (LocalEntity<LocationTag> tag in locationTagEntities) {
      if (tag.item.name.toLowerCase().contains(query.toLowerCase())) {
        result[tag] = [];
      }
    }
    final allFiles = await getAllFilesForSearch();
    final filesWithLocation = allFiles
        .where((file) => file.hasLocation)
        .toList();
    for (LocalEntity<LocationTag> tag in result.keys) {
      result[tag] = filesInsideLocationTag(
        filesWithLocation,
        tag.item.centerPoint,
        tag.item.radius,
      );
    }
    if (showNoLocation) {
      final noLocationFiles = allFiles.where((file) {
        return file.isOwner && !file.hasLocation;
      }).toList();
      if (noLocationFiles.isNotEmpty) {
        searchResults.add(
          GenericSearchResult(
            ResultType.fileType,
            noLocationName,
            noLocationFiles,
          ),
        );
      }
    }
    if (showNoLocationTag) {
      _logger.info("finding photos with no location tag");
      final taggedFiles = <EnteFile>{};
      for (LocalEntity<LocationTag> tag in locationTagEntities) {
        taggedFiles.addAll(
          filesInsideLocationTag(
            filesWithLocation,
            tag.item.centerPoint,
            tag.item.radius,
          ),
        );
      }
      final noLocationTagFiles = filesWithLocation
          .where((file) => !taggedFiles.contains(file))
          .toList();
      if (noLocationTagFiles.isNotEmpty) {
        searchResults.add(
          GenericSearchResult(
            ResultType.fileType,
            noLocationTagName,
            noLocationTagFiles,
          ),
        );
      }
    }
    final locationTagNames = <String>{};
    for (MapEntry<LocalEntity<LocationTag>, List<EnteFile>> entry
        in result.entries) {
      if (entry.value.isNotEmpty) {
        locationTagNames.add(entry.key.item.name);
        searchResults.add(_locationTagResult(entry.key, entry.value));
      }
    }
    Map<String, List<EnteFile>> countries;
    try {
      countries = await locationService.getFilesInCountry(
        filesWithLocation,
        query,
        locale,
      );
    } catch (e, s) {
      _logger.warning("Failed to search countries", e, s);
      countries = {};
    }
    final sortedCountries = countries.keys.toList()
      ..sort((a, b) => countries[b]!.length.compareTo(countries[a]!.length));
    for (final country in sortedCountries) {
      if (!locationTagNames.add(country)) continue;
      searchResults.add(
        GenericSearchResult(ResultType.location, country, countries[country]!),
      );
    }
    final results = await locationService.getFilesInCity(
      filesWithLocation,
      query,
    );
    final List<City> sortedByResultCount = results.keys.toList()
      ..sort((a, b) => results[b]!.length.compareTo(results[a]!.length));
    for (final city in sortedByResultCount) {
      if (!locationTagNames.contains(city.city)) {
        searchResults.add(
          GenericSearchResult(
            ResultType.location,
            city.city,
            results[city]!,
            params: {
              kLocationParamID: "${city.country}_${city.lat}_${city.lng}",
            },
          ),
        );
      }
    }
    return searchResults;
  }

  Future<Map<String, List<EnteFile>>> getClusterFilesForPersonID(
    String personID,
  ) async {
    final clusters = await mlDataDB.getFileIdToClusterIDSet(personID);
    final files = await _faceFiles(clusters, const []);
    final clusterIDToFiles = <String, List<EnteFile>>{};
    for (final entry in files.entries) {
      for (final cluster in clusters[entry.key]!) {
        clusterIDToFiles.putIfAbsent(cluster, () => []).add(entry.value);
      }
    }
    return clusterIDToFiles;
  }

  Future<List<EnteFile>> getFilesForPerson(
    PersonEntity? person, {
    bool includeManualAssigned = true,
    bool sortOnTime = true,
  }) async {
    if (person == null) return [];
    final clusters = await mlDataDB.getFileIdToClusterIDSet(person.remoteID);
    final matches = await _faceFiles(
      clusters,
      includeManualAssigned ? [person] : const [],
    );
    final files = matches.values.toList();
    if (sortOnTime) {
      sortFilesByGalleryTime(files);
    }
    return files;
  }

  Future<Map<int, EnteFile>> _faceFiles(
    Map<int, Set<String>> clusters,
    Iterable<PersonEntity> persons,
  ) async {
    // An edit can finish or start while the files are being resolved.
    await _removePendingMatches(clusters);
    final files = await getFilesForLocalIntIds(
      clusters.keys.followedBy(persons.expand((p) => p.data.manuallyAssigned)),
    );
    await _removePendingMatches(clusters);
    for (final person in persons) {
      for (final id in person.data.manuallyAssigned) {
        clusters.putIfAbsent(id, () => <String>{}).add(person.remoteID);
      }
    }
    files.removeWhere((id, _) => !clusters.containsKey(id));
    return files;
  }

  Future<FileLoadResult> localFaceFiles(
    String clusterID,
    int start,
    int end, {
    bool? asc,
  }) async {
    if (!hasGrantedMLConsent) return FileLoadResult([], false);
    final matches = await mlDataDB.getFileIdToClusterIDSetForCluster({
      clusterID,
    });
    await _removePendingMatches(matches);
    final files = await getFilesForLocalIntIds(
      matches.keys,
      start: start,
      end: end,
      asc: asc ?? false,
    );
    await _removePendingMatches(files);
    return FileLoadResult(files.values.toList(), false);
  }

  GenericSearchResult _personResult(
    PersonEntity person,
    List<EnteFile> files,
    String coverHeroTagPrefix,
  ) {
    final id = person.remoteID;
    return GenericSearchResult(
      ResultType.faces,
      person.data.name,
      files,
      params: {
        kPersonParamID: id,
        kPersonPinned: person.data.isPinned,
        kPersonWidgetKey: person.data.avatarFaceID ?? id,
      },
      onResultTap: (context) {
        routeToPage(
          context,
          PeoplePage(
            person: person,
            searchResult: null,
            tagPrefix: "${ResultType.faces}_$id",
            coverHeroTag: PersonFaceWidget.coverHeroTag(
              tagPrefix: coverHeroTagPrefix,
              personId: id,
            ),
          ),
          useFadeTransition: true,
        );
      },
    );
  }

  Future<List<GenericSearchResult>> getPersonSearchResults(String query) async {
    if (!hasGrantedMLConsent) return [];
    final normalized = query.toLowerCase().trim();
    if (normalized.isEmpty) return [];
    final results = <GenericSearchResult>[];
    for (final person in await PersonService.instance.getPersons()) {
      if (person.data.isIgnored ||
          !person.data.name.toLowerCase().contains(normalized)) {
        continue;
      }
      final files = await getFilesForPerson(person);
      if (files.isNotEmpty) {
        results.add(_personResult(person, files, "people_search"));
      }
    }
    return results;
  }

  Future<List<GenericSearchResult>> getAllFace(
    int? limit, {
    String coverHeroTagPrefix = "people_search",
  }) async {
    try {
      if (!hasGrantedMLConsent) return [];
      final persons = await PersonService.instance.getPersonsMap();
      final assignments = await mlDataDB.getClusterIDToPersonID();
      final clusters = await mlDataDB.getFileIdToClusterIds();
      final allFiles = await _faceFiles(clusters, persons.values);
      final groups = <String, List<EnteFile>>{};
      for (final file in allFiles.entries) {
        final ids = clusters[file.key]!
            .map((id) => assignments[id] ?? id)
            .toSet();
        for (final id in ids) {
          groups.putIfAbsent(id, () => []).add(file.value);
        }
      }
      final facesResult = <GenericSearchResult>[];
      for (final entry in groups.entries) {
        final clusterId = entry.key;
        final files = entry.value;
        final person = persons[clusterId];
        if (person != null) {
          if (!person.data.isIgnored) {
            facesResult.add(_personResult(person, files, coverHeroTagPrefix));
          }
          continue;
        }
        facesResult.add(
          GenericSearchResult(
            ResultType.faces,
            "",
            files,
            params: {kClusterParamId: clusterId},
            onResultTap: (ctx) {
              routeToPage(
                ctx,
                ClusterPage(
                  files,
                  tagPrefix: "${ResultType.faces.toString()}_$clusterId",
                  coverHeroTag: PersonFaceWidget.coverHeroTag(
                    tagPrefix: coverHeroTagPrefix,
                    clusterID: clusterId,
                  ),
                  clusterID: clusterId,
                ),
                useFadeTransition: true,
              );
            },
          ),
        );
      }
      if (facesResult.isEmpty) return [];
      sortPeopleFaces(
        facesResult,
        PeopleSortConfig(
          sortKey: localSettings.peopleSortKey(),
          nameSortAscending: localSettings.peopleNameSortAscending,
          updatedSortAscending: localSettings.peopleUpdatedSortAscending,
          photosSortAscending: localSettings.peoplePhotosSortAscending,
        ),
      );
      if (limit != null) {
        return facesResult.sublist(0, min(limit, facesResult.length));
      }
      return facesResult;
    } catch (e, s) {
      _logger.severe("Error in getAllFace", e, s);
      rethrow;
    }
  }

  GenericSearchResult _locationTagResult(
    LocalEntity<LocationTag> tag,
    List<EnteFile> files,
  ) => GenericSearchResult(
    ResultType.location,
    tag.item.name,
    files,
    params: {kLocationParamID: tag.id, kLocationParam: tag},
    onResultTap: (ctx) => routeToPage(
      ctx,
      LocationScreen(tag, coverHeroTag: "${ResultType.location}_${tag.id}"),
      useFadeTransition: true,
    ),
  );

  Future<List<GenericSearchResult>> getAllLocationTags(int? limit) async {
    try {
      final List<GenericSearchResult> tagSearchResults = [];
      final locationTagEntities = await locationService.getLocationTags();
      final allFiles = await getAllFilesForSearch();
      final filesWithLocation = allFiles
          .where((file) => file.hasLocation)
          .toList();
      final taggedFiles = <EnteFile>{};
      for (final tag in locationTagEntities) {
        if (limit != null && tagSearchResults.length >= limit) break;
        final filesInTag = filesInsideLocationTag(
          filesWithLocation,
          tag.item.centerPoint,
          tag.item.radius,
        );
        if (limit != null && filesInTag.isEmpty) continue;
        tagSearchResults.add(_locationTagResult(tag, filesInTag));
        taggedFiles.addAll(filesInTag);
      }

      if (limit == null || tagSearchResults.length < limit) {
        final filesWithNoLocTag = filesWithLocation
            .where((file) => !taggedFiles.contains(file))
            .toList();
        final results = await locationService.getFilesInCity(
          filesWithNoLocTag,
          '',
        );
        final List<City> sortedByResultCount = results.keys.toList()
          ..sort((a, b) => results[b]!.length.compareTo(results[a]!.length));
        for (final city in sortedByResultCount) {
          if (limit != null && tagSearchResults.length >= limit) break;
          if (results[city]!.isEmpty) continue;
          tagSearchResults.add(
            GenericSearchResult(
              ResultType.locationSuggestion,
              city.city,
              results[city]!,
              params: {
                kLocationParamID: "${city.country}_${city.lat}_${city.lng}",
              },
            ),
          );
        }
      }
      return tagSearchResults;
    } catch (e) {
      _logger.severe("Error in getAllLocationTags", e);
      return [];
    }
  }

  Future<List<GenericSearchResult>> getDateResults(
    BuildContext context,
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];

    final parsedDate = DateParseService.instance.parse(query);

    if (parsedDate.isEmpty) {
      return searchResults;
    }
    if (parsedDate.day == null &&
        parsedDate.month != null &&
        parsedDate.year != null) {
      final month = parsedDate.month!;
      final year = parsedDate.year!;
      final monthYearFiles = await _getFilesForCalendarDate(
        month: month,
        year: year,
      );
      if (monthYearFiles.isNotEmpty) {
        final monthName = DateParseService.instance.getMonthName(month);
        final name = '$monthName $year';
        searchResults.add(
          GenericSearchResult(ResultType.month, name, monthYearFiles),
        );
      }
    } else if (parsedDate.day != null && parsedDate.month != null) {
      final int day = parsedDate.day!;
      final int month = parsedDate.month!;
      final int? year = parsedDate.year; // nullable for generic dates

      final matchedFiles = await _getFilesForCalendarDate(
        day: day,
        month: month,
        year: year,
      );

      if (matchedFiles.isNotEmpty) {
        final monthName = DateParseService.instance.getMonthName(month);
        final name = '$day $monthName${year != null ? ' $year' : ''}';
        searchResults.add(
          GenericSearchResult(ResultType.event, name, matchedFiles),
        );
      }
    }
    return searchResults;
  }

  Future<List<GenericSearchResult>> getMagicSearchResults(
    BuildContext context,
    String query,
  ) async {
    final List<GenericSearchResult> searchResults = [];
    late List<EnteFile> files;
    late String resultForQuery;
    try {
      (resultForQuery, files) = await SemanticSearchService.instance
          .searchScreenQuery(query);
    } catch (e, s) {
      _logger.severe("Error occurred during magic search", e, s);
      return searchResults;
    }
    if (files.isNotEmpty && resultForQuery == query) {
      searchResults.add(
        GenericSearchResult(
          ResultType.magic,
          query,
          files,
          onResultTap: (context) {
            routeToPage(
              context,
              MagicResultScreen(
                files,
                name: query,
                enableGrouping: false,
                heroTag: GenericSearchResult(
                  ResultType.magic,
                  query,
                  files,
                ).heroTag(),
              ),
              useFadeTransition: true,
            );
          },
        ),
      );
    }
    return searchResults;
  }

  List<MonthData> _getMatchingMonths(BuildContext context, String query) {
    return getMonthData(context)
        .where(
          (monthData) =>
              monthData.name.toLowerCase().startsWith(query.toLowerCase()),
        )
        .toList();
  }
}
