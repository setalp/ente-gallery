import "package:logging/logging.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/models/device_collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/search/device_album_search_result.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/module/metadata/local_file.dart";
import "package:photos/services/search_query_service.dart";
import "package:photos/services/sync/import/local_assets.dart";
import "package:photos/ui/device_picker/device_media_library.dart";
import "package:photos/ui/device_picker/device_picker_controller.dart";

Future<DeviceAlbumSearchResult?> deviceAlbumPickerResult(
  DeviceMediaLibrary library,
  AssetPathEntity album, {
  bool filenameMatches = false,
}) async {
  try {
    final (cover, count) = await (
      library.readFirstPage(album, 1),
      filenameMatches ? Future.value(0) : library.count(album),
    ).wait;
    final collection = DeviceCollection(
      album.id,
      album.name,
      count: count,
      thumbnail: cover.isEmpty ? null : fileFromAsset(album.name, cover.first),
    );
    if (filenameMatches) {
      return cover.isEmpty ? null : PickerFilenameResult(album, collection);
    }
    return DeviceAlbumSearchResult(collection);
  } catch (error, stack) {
    Logger(
      "DevicePicker",
    ).warning("Could not read device folder preview", error, stack);
    return filenameMatches
        ? null
        : DeviceAlbumSearchResult(DeviceCollection(album.id, album.name));
  }
}

class PickerFilenameResult extends DeviceAlbumSearchResult {
  PickerFilenameResult(this.album, super.deviceCollection);

  final AssetPathEntity album;

  @override
  ResultType type() => ResultType.file;
}

Future<List<DeviceAlbumSearchResult>> searchLocalPickerAlbums(
  DevicePickerController model,
  String query,
) async {
  final normalized = query.toLowerCase();
  final folders = model.albums.where(
    (album) => !album.isAll && album.name.toLowerCase().contains(normalized),
  );
  final searches = [
    for (final folder in folders.take(20))
      deviceAlbumPickerResult(model.library, folder),
  ];
  final recent = model.recentAlbum;
  if (recent != null && !query.contains('\u0000')) {
    const columns = CustomColumns.android;
    final types = [
      if (recent.type.containsImage()) 1,
      if (recent.type.containsVideo()) 3,
    ];
    final name = query.replaceAll("'", "''");
    final filenames = recent.copyWith(
      name: query,
      filterOption: CustomFilter.sql(
        where:
            "${columns.mediaType} IN (${types.join(',')}) AND "
            "instr(lower(_display_name), lower('$name')) > 0",
        orderBy: [OrderByItem.desc(columns.id)],
      ),
    );
    searches.add(
      deviceAlbumPickerResult(model.library, filenames, filenameMatches: true),
    );
  }
  final results = await Future.wait(searches);
  return results.nonNulls.toList();
}

Future<void> resolveLocalSearchFiles(
  DevicePickerController model,
  Iterable<EnteFile> files,
  Map<String, EnteFile?> eligible,
  bool Function() isCurrent,
) async {
  final indexed = {
    for (final file in files)
      if (file.localID case final id? when !eligible.containsKey(id)) id: file,
  };
  if (indexed.isEmpty) return;
  final access = model.permission;
  try {
    var pending = {
      for (final file in indexed.entries)
        file.key: model.mediaRevision(file.key) ?? file.value.mediaRevision,
    };
    // A rename can occur between PhotoManager's title and the revision read.
    // Retry only changed rows once, omitting any that keep changing.
    for (var attempt = 0; attempt < 2 && pending.isNotEmpty; attempt++) {
      final assets = await accessiblePickerAssets(
        model,
        pending.keys,
        isCurrent,
      );
      if (!isCurrent()) return;
      final displayed = await pickerAssets(assets.values);
      if (!isCurrent()) return;
      final changed = <String, int>{};
      for (final id in pending.keys) {
        final item = displayed[id];
        if (item?.revision case final revision? when revision != pending[id]) {
          changed[id] = revision;
          continue;
        }
        eligible[id] = item == null
            ? null
            : devicePickerFileFromAsset(
                '',
                item.asset,
                indexed[id],
                revision: item.revision,
              );
      }
      pending = changed;
    }
  } catch (error, stack) {
    final permission = await model.library.permission(request: false);
    if (!permission.hasAccess || permission != access) rethrow;
    Logger("DevicePicker").warning("Could not read search media", error, stack);
  }
}

// Different providers may match the same ID for different revisions.
List<EnteFile> localPickerMatches(
  GenericSearchResult result,
  Map<String, EnteFile?> eligible,
) {
  final isFile = result.type() == ResultType.file;
  final name =
      isFile &&
          !result.name().startsWith(SearchQueryService.localFileIDsSearchPrefix)
      ? RegExp(result.name(), caseSensitive: false)
      : null;
  final matches = <String, EnteFile>{};
  for (final indexed in result.resultFiles()) {
    final file = eligible[indexed.localID];
    if (file == null) continue;
    if (isFile
        ? name == null || name.hasMatch(file.displayName)
        : matchesPickerRevision(indexed, file)) {
      matches[indexed.localID!] = file;
    }
  }
  return matches.values.toList();
}

Future<Map<String, AssetEntity>> accessiblePickerAssets(
  DevicePickerController model,
  Iterable<String> ids,
  bool Function() isCurrent,
) async {
  final recent = model.recentAlbum;
  if (!model.hasAccess || recent == null) return {};
  return loadLocalAssetsById(
    ids,
    type: recent.type,
    isCurrent: isCurrent,
    read: (filter, size) => model.library.readFirstPage(
      recent.copyWith(filterOption: filter),
      size,
    ),
  );
}
