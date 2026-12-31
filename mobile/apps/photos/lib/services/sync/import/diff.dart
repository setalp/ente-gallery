import "package:computer/computer.dart";
import "package:photos/services/sync/import/model.dart";

class LocalDiffResult {
  final Set<String> missingLocalIDs;
  final Map<String, Set<String>> newPathToLocalIDs;
  final Map<String, Set<String>> deletePathToLocalIDs;

  LocalDiffResult({
    required this.missingLocalIDs,
    required this.newPathToLocalIDs,
    required this.deletePathToLocalIDs,
  });
}

Future<LocalDiffResult> getDiffFromExistingImport(
  List<LocalPathAsset> assets,
  Set<String> existingIDs,
  Map<String, Set<String>> pathToLocalIDs,
) async {
  final Map<String, dynamic> args = <String, dynamic>{};
  args['assets'] = assets;
  args['existingIDs'] = existingIDs;
  args['pathToLocalIDs'] = pathToLocalIDs;
  return Computer.shared().compute(
    _getLocalAssetsDiff,
    param: args,
    taskName: "getLocalAssetsDiff",
  );
}

LocalDiffResult _getLocalAssetsDiff(Map<String, dynamic> args) {
  final List<LocalPathAsset> onDeviceLocalPathAsset = args['assets'];
  final missingLocalIDs = Set<String>.of(args['existingIDs']);
  // This isolate owns the snapshot. Anything left after matching current
  // assets is stale, including all mappings of a now-empty folder.
  final Map<String, Set<String>> removedPathToLocalIDs = args['pathToLocalIDs'];
  final Map<String, Set<String>> newPathToLocalIDs = <String, Set<String>>{};

  for (final localPathAsset in onDeviceLocalPathAsset) {
    final String pathID = localPathAsset.pathID;
    final Set<String> candidateLocalIDsForRemoval =
        removedPathToLocalIDs[pathID] ?? <String>{};
    final Set<String> missingLocalIDsInPath = <String>{};
    for (final String localID in localPathAsset.localIDs) {
      missingLocalIDs.remove(localID);
      if (!candidateLocalIDsForRemoval.remove(localID)) {
        missingLocalIDsInPath.add(localID);
      }
    }
    if (missingLocalIDsInPath.isNotEmpty) {
      newPathToLocalIDs[pathID] = missingLocalIDsInPath;
    }
  }
  removedPathToLocalIDs.removeWhere((_, ids) => ids.isEmpty);
  return LocalDiffResult(
    missingLocalIDs: missingLocalIDs,
    newPathToLocalIDs: newPathToLocalIDs,
    deletePathToLocalIDs: removedPathToLocalIDs,
  );
}
