import "package:photos/db/memories_db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;

MemoriesDB get memoriesDB => MemoriesDB.localGalleryInstance;

bool _isVisible(EnteFile file) =>
    file.magicMetadata.visibility == visibleVisibility;

Future<Map<int, EnteFile>> getVisibleMemoryFiles(
  Iterable<int> ids, {
  bool requireIndexed = true,
}) async {
  final search = SearchService.instance;
  final files = requireIndexed
      ? await search.getSemanticMatches(ids)
      : await search.getFilesForLocalIntIds(ids);
  return files..removeWhere((_, file) => !_isVisible(file));
}

Future<Map<int, EnteFile>> getFilesAndMapForMemories() async {
  final sourceFiles = await SearchService.instance.getAllFilesForSearch();
  final screenshotFolders = {
    for (final name
        in sourceFiles.map((file) => file.deviceFolder).nonNulls.toSet())
      if (rust.isScreenshotName(name: name)) name,
  };
  final candidateFiles = <EnteFile>[];
  for (final file in sourceFiles) {
    final localId = file.localID;
    if (localId == null || localId.isEmpty || file.creationTime == null) {
      continue;
    }
    if (!_isVisible(file) || screenshotFolders.contains(file.deviceFolder)) {
      continue;
    }
    candidateFiles.add(file);
  }
  final localIdToIntId = await OfflineFilesDB.instance.ensureLocalIntIds(
    candidateFiles.map((file) => file.localID!),
  );
  final allFileIdsToFile = <int, EnteFile>{};
  for (final file in candidateFiles) {
    final key = localIdToIntId[file.localID];
    if (key != null) {
      allFileIdsToFile[key] = file;
    }
  }
  return allFileIdsToFile;
}
