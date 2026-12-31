import "package:logging/logging.dart";
import "package:photos/src/rust/api/ml_indexing_api.dart" show MlAnalysis;

class MLResult {
  final int fileId;
  final MlAnalysis analysis;
  final bool facesRan;
  final bool clipRan;

  final int remoteFlags;

  bool get ranML => facesRan || clipRan;

  MLResult({
    required this.fileId,
    required this.analysis,
    required this.facesRan,
    required this.clipRan,
    required this.remoteFlags,
  });
}

T getFileIdFromFaceId<T extends Object>(String faceId) {
  final String faceIdSplit = faceId.substring(0, faceId.indexOf('_'));
  try {
    if (T == int) {
      return int.parse(faceIdSplit) as T;
    }
    if (T == String) {
      return faceIdSplit as T;
    }
  } catch (e) {
    Logger("FaceID").severe("Error parsing faceId: $faceId with type $T", e);
  }
  throw ArgumentError("Unsupported type: $T");
}

int? tryGetFileIdFromFaceId(String faceId) {
  try {
    return int.tryParse(faceId.substring(0, faceId.indexOf('_')));
  } catch (e, s) {
    Logger("FaceID").severe("Error parsing faceId: $faceId", e, s);
    return null;
  }
}
