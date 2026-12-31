import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/file/trash_file.dart";

extension FilePropsExtn on EnteFile {
  bool get isLivePhoto => fileType == FileType.livePhoto;

  bool get isMotionPhoto => (pubMagicMetadata?.mvi ?? 0) > 0;

  bool get isLiveOrMotionPhoto => isLivePhoto || isMotionPhoto;

  bool get isOwner => ownerID == null;

  bool get isVideo => fileType == FileType.video;

  bool get hasDims => height > 0 && width > 0;

  bool? isPanorama() {
    if (fileType != FileType.image) {
      return false;
    }
    if (pubMagicMetadata?.mediaType != null) {
      return (pubMagicMetadata!.mediaType! & 1) == 1;
    }
    return null;
  }

  bool get isTrash => this is TrashFile;
  TrashFile? get asTrashFile => (this is TrashFile) ? this as TrashFile : null;

  String? get cameraMake => pubMagicMetadata?.cameraMake;

  String? get cameraModel => pubMagicMetadata?.cameraModel;

  String? get cameraLabel {
    final make = cameraMake?.trim();
    final model = cameraModel?.trim();
    if ((make == null || make.isEmpty) && (model == null || model.isEmpty)) {
      return null;
    }
    if (make != null && make.isNotEmpty && model != null && model.isNotEmpty) {
      return '$make $model';
    }
    return model ?? make;
  }
}
