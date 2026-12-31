import 'package:collection/collection.dart';
import 'package:computer/computer.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_import_progress.dart';
import 'package:photos/models/file/file.dart';
import "package:photos/module/metadata/asset_date_times.dart";
import "package:photos/module/metadata/local_file.dart";
import "package:photos/services/sync/import/model.dart";
import 'package:tuple/tuple.dart';

final _logger = Logger("FileSyncUtil");
const ignoreSizeConstraint = SizeConstraint(ignoreSize: true);
const assetFetchPageSize = 2000;

Future<Tuple2<List<LocalPathAsset>, List<EnteFile>>> getLocalPathAssetsAndFiles(
  int fromTime,
  int toTime,
) async {
  final pathEntities = await _getGalleryList(
    updateFromTime: fromTime,
    updateToTime: toTime,
  );
  final List<LocalPathAsset> localPathAssets = [];

  // A move can expose the same ID twice. Keep the latest folder and title.
  final files = <String, EnteFile>{};
  for (AssetPathEntity pathEntity in pathEntities) {
    final List<AssetEntity> assetsInPath = await _getAllAssetLists(pathEntity);
    late Tuple2<Set<String>, List<EnteFile>> result;
    if (assetsInPath.isEmpty) {
      result = const Tuple2({}, []);
    } else {
      try {
        result = await Computer.shared().compute(
          _getLocalIDsAndFilesFromAssets,
          param: <String, dynamic>{
            "pathName": pathEntity.name,
            "fromTime": fromTime,
            "assetList": assetsInPath,
          },
          taskName:
              "getLocalPathAssetsAndFiles-${pathEntity.name}-count-${assetsInPath.length}",
        );
      } catch (e, s) {
        _logger.severe("_getLocalIDsAndFilesFromAssets failed", e, s);
        _logger.info("Failed for pathEntity: ${pathEntity.name}");
        rethrow;
      }

      for (final file in result.item2) {
        files[file.localID!] = file;
      }
    }
    localPathAssets.add(
      LocalPathAsset(
        localIDs: result.item1,
        pathName: pathEntity.name,
        pathID: pathEntity.id,
      ),
    );
  }
  return Tuple2(localPathAssets, files.values.toList());
}

Future<List<Tuple2<AssetPathEntity, String>>>
getDeviceFolderWithCountAndCoverID() async {
  final List<Tuple2<AssetPathEntity, String>> result = [];
  final pathEntities = await _getGalleryList(forCover: true);
  for (AssetPathEntity pathEntity in pathEntities) {
    final latestEntity = await pathEntity.getAssetListPaged(page: 0, size: 1);
    final String localCoverID = latestEntity.isEmpty
        ? ''
        : latestEntity.first.id;
    result.add(Tuple2(pathEntity, localCoverID));
  }
  return result;
}

Future<(List<LocalPathAsset>, List<EnteFile>, Map<String, EnteFile>)>
getAllLocalAssets(
  Map<String, int?> existing,
  Map<String, Set<String>> pathToLocalIDs, {
  required Set<String> ambiguousIDs,
  required Map<String, int> revisions,
  required Future<Set<String>> Function(Iterable<String>) verifyIdentities,
}) async {
  final assetPaths = await _getGalleryList();
  final List<LocalPathAsset> localPathAssets = [];
  final changed = <String, EnteFile>{};
  final added = <String, EnteFile>{};
  for (final assetPath in assetPaths) {
    final indexed = pathToLocalIDs[assetPath.id];
    bool indexedHere(String id) =>
        (indexed?.contains(id) ?? false) && !ambiguousIDs.contains(id);
    final assets = await _getAllAssetLists(assetPath);
    final localIDs = {for (final asset in assets) asset.id};
    // Reuse an incremental check only while the file is in the same folder.
    final replaced = await verifyIdentities(
      localIDs.where((id) => !revisions.containsKey(id) || !indexedHere(id)),
    );
    for (final id in replaced) {
      changed.remove(id);
    }
    for (final asset in assets) {
      // Copies and moves can preserve timestamps and miss the incremental scan.
      final id = asset.id;
      final revision = revisions[id];
      final isNew =
          !existing.containsKey(id) ||
          replaced.contains(id) ||
          added.containsKey(id);
      if (isNew ||
          !indexedHere(id) ||
          (revision != null && revision != existing[id]) ||
          changed.containsKey(id)) {
        (isNew ? added : changed)[id] = fileFromAsset(assetPath.name, asset)
          ..mediaRevision = revision;
      }
    }
    // Consume incremental checks once. Seeing an ID in another folder means
    // it may have moved during this scan and needs a fresh generation.
    for (final id in localIDs) {
      revisions.remove(id);
    }
    localPathAssets.add(
      LocalPathAsset(
        localIDs: localIDs,
        pathName: assetPath.name,
        pathID: assetPath.id,
      ),
    );
  }
  return (localPathAssets, changed.values.toList(), added);
}

Future<List<AssetPathEntity>> _getGalleryList({
  final int? updateFromTime,
  final int? updateToTime,
  bool forCover = false,
}) {
  final option = FilterOption(
    needTitle: !forCover,
    sizeConstraint: ignoreSizeConstraint,
  );
  final filterOptionGroup = FilterOptionGroup(
    imageOption: option,
    videoOption: option,
    createTimeCond: DateTimeCond.def().copyWith(ignore: true),
    containsPathModified: forCover,
    orders: [
      if (forCover)
        const OrderOption(type: OrderOptionType.createDate, asc: false),
    ],
  );
  if (updateFromTime != null && updateToTime != null) {
    filterOptionGroup.updateTimeCond = DateTimeCond(
      min: DateTime.fromMillisecondsSinceEpoch(updateFromTime ~/ 1000),
      max: DateTime.fromMillisecondsSinceEpoch(updateToTime ~/ 1000),
    );
  }
  return PhotoManager.getAssetPathList(
    hasAll: false,
    type: RequestType.common,
    filterOption: filterOptionGroup,
  );
}

// PhotoManager omits unreadable rows. A short page need not be the last.
Future<List<AssetEntity>> _getAllAssetLists(AssetPathEntity pathEntity) async {
  final count = await pathEntity.assetCountAsync;
  final result = <AssetEntity>[];
  for (var offset = 0; offset < count; offset += assetFetchPageSize) {
    result.addAll(
      await pathEntity.getAssetListPaged(
        page: offset ~/ assetFetchPageSize,
        size: assetFetchPageSize,
      ),
    );
    Bus.instance.fire(LocalImportProgressEvent(pathEntity.name, result.length));
  }
  return result;
}

// Runs in a worker isolate because a device folder can contain thousands of
// assets and this loop constructs metadata for the full folder. Re-benchmark
// large imports before moving this work onto the UI isolate.
Tuple2<Set<String>, List<EnteFile>> _getLocalIDsAndFilesFromAssets(
  Map<String, dynamic> args,
) {
  final pathName = args["pathName"] as String;
  final assetList = args["assetList"] as List<AssetEntity>;
  final fromTime = args["fromTime"] as int;
  final List<EnteFile> files = [];
  final Set<String> localIDs = {};
  for (final entity in assetList) {
    localIDs.add(entity.id);
    if (isAssetAtOrAfterSyncCutoff(entity, fromTime)) {
      files.add(fileFromAsset(pathName, entity));
    }
  }
  return Tuple2(localIDs, files);
}

Future<Map<String, AssetEntity>> loadLocalAssetsById(
  Iterable<String> ids, {
  RequestType type = RequestType.common,
  Future<List<AssetEntity>> Function(CustomFilter, int)? read,
  bool Function()? isCurrent,
}) async {
  final matches = <String, AssetEntity>{};
  for (final chunk in ids.map(int.tryParse).nonNulls.slices(256)) {
    final filter = CustomFilter.sql(
      where: "${CustomColumns.android.id} IN (${chunk.join(",")})",
      orderBy: [OrderByItem.asc(CustomColumns.android.id)],
    );
    final assets =
        await (read?.call(filter, chunk.length) ??
            PhotoManager.getAssetListRange(
              start: 0,
              end: chunk.length,
              filterOption: filter,
              type: type,
            ));
    if (isCurrent?.call() == false) return {};
    for (final asset in assets) {
      if ((asset.type == AssetType.image && type.containsImage()) ||
          (asset.type == AssetType.video && type.containsVideo())) {
        matches[asset.id] = asset;
      }
    }
  }
  return matches;
}
