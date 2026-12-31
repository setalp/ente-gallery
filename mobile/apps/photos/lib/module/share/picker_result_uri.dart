import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";

Future<String?> getPickerResultUri(EnteFile file) async {
  return await (await file.getAsset)?.getMediaUrl() ??
      (await getFile(file))?.uri.toString();
}
