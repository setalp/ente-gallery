import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/metadata/local_file.dart";
import "package:photos/utils/device_info.dart";

typedef PickerAsset = ({AssetEntity asset, int? revision});

// Picker-only launches can skip sync. Pin the displayed revision even for
// unindexed assets, and omit rows that disappeared since PhotoManager read them.
Future<Map<String, PickerAsset>> pickerAssets(
  Iterable<AssetEntity> assets,
) async {
  if (assets.isEmpty) return {};
  final revisions = supportsDeviceFolders
      ? (await LocalMediaClient.instance.assetVersions(
          assets.map((asset) => asset.id).toList(),
        )).$2
      : null;
  return {
    for (final asset in assets)
      if (revisions == null || revisions.containsKey(asset.id))
        asset.id: (asset: asset, revision: revisions?[asset.id]),
  };
}

bool matchesPickerRevision(EnteFile indexed, EnteFile current) =>
    (current.mediaRevision == null ||
        current.mediaRevision == indexed.mediaRevision) &&
    (indexed.modificationTime == null ||
        indexed.modificationTime == current.modificationTime);

EnteFile devicePickerFileFromAsset(
  String folder,
  AssetEntity asset,
  EnteFile? indexed, {
  int? revision,
}) {
  final file = fileFromAsset(folder, asset)..mediaRevision = revision;
  if (indexed == null || !matchesPickerRevision(indexed, file)) return file;
  file.mediaRevision ??= indexed.mediaRevision;
  file.creationTime = indexed.creationTime ?? file.creationTime;
  file.localDateTime = indexed.localDateTime;
  final metadata = indexed.pubMmdEncodedJson;
  if (metadata != null && metadata != '{}') {
    file.pubMmdEncodedJson = metadata;
    if (!indexed.hasDimensions) {
      applyDisplayDimensions(
        file,
        asset.orientatedWidth,
        asset.orientatedHeight,
      );
    }
  }
  return file;
}

abstract interface class DeviceMediaLibrary {
  Future<PermissionState> permission({required bool request});
  Future<List<AssetPathEntity>> albums();
  Future<List<AssetEntity>> read(
    AssetPathEntity album, {
    required int start,
    required int end,
  });
  Future<List<AssetEntity>> readFirstPage(AssetPathEntity album, int size);
  Future<AssetEntity?> resolve(String id);
  Future<Map<String, EnteFile>> files(List<String> localIDs);
  Future<int> count(AssetPathEntity album);
}

class PhotoManagerDeviceLibrary implements DeviceMediaLibrary {
  const PhotoManagerDeviceLibrary({this.requestType = RequestType.common});

  final RequestType requestType;

  @override
  Future<PermissionState> permission({required bool request}) {
    final option = PermissionRequestOption(
      androidPermission: AndroidPermission(
        type: requestType,
        mediaLocation: true,
      ),
    );
    return request
        ? PhotoManager.requestPermissionExtend(requestOption: option)
        : PhotoManager.getPermissionState(requestOption: option);
  }

  @override
  Future<List<AssetPathEntity>> albums() => PhotoManager.getAssetPathList(
    type: requestType,
    filterOption: FilterOptionGroup(
      imageOption: const FilterOption(
        sizeConstraint: SizeConstraint(ignoreSize: true),
      ),
      videoOption: const FilterOption(
        sizeConstraint: SizeConstraint(ignoreSize: true),
      ),
      createTimeCond: DateTimeCond.def().copyWith(ignore: true),
      orders: [const OrderOption(type: OrderOptionType.createDate)],
    ),
  );

  @override
  Future<List<AssetEntity>> read(
    AssetPathEntity album, {
    required int start,
    required int end,
  }) => album.getAssetListRange(start: start, end: end);

  @override
  Future<List<AssetEntity>> readFirstPage(AssetPathEntity album, int size) =>
      album.getAssetListPaged(page: 0, size: size);

  @override
  Future<Map<String, EnteFile>> files(List<String> localIDs) async {
    final files = await FilesDB.instance.getLocalFiles(localIDs);
    return {for (final file in files) file.localID!: file};
  }

  @override
  Future<int> count(AssetPathEntity album) => album.assetCountAsync;

  @override
  Future<AssetEntity?> resolve(String id) => AssetEntity.fromId(id);
}
