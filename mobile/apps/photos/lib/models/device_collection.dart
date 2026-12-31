import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:photos/models/file/file.dart';

class DeviceCollection {
  final MediaFolder? folder;
  final String id;
  final String name;
  final int count;
  final int modifiedAt;
  EnteFile? thumbnail;

  DeviceCollection(
    this.id,
    this.name, {
    this.folder,
    this.count = 0,
    this.modifiedAt = 0,
    this.thumbnail,
  });

  factory DeviceCollection.fromFolder(MediaFolder folder) => DeviceCollection(
    folder.id,
    folder.name,
    folder: folder,
    count: folder.count,
    modifiedAt: folder.modifiedAt,
  );

  bool matchesQuery(String query) =>
      name.toLowerCase().contains(query) ||
      (folder?.path.toLowerCase().contains(query) ?? false);
}
