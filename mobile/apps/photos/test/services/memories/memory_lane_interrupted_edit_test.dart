import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/utils/ml_util.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'a queued replacement cannot expose the old face before analysis',
    () async {
      await seedTimeline();
      await lane.init();
      expect(await visibleGroupLengths(), [8, 8]);
      final id = (await cache.getTimeline(laneGroup))!.entries.first.fileId;
      final keys = OfflineFilesDB.instance;
      final suspended = await keys.getOrCreateLocalIntId('unmounted');
      await keys.recordIdentities({'reused': 'old'});
      final retired = await keys.getOrCreateLocalIntId('reused');
      api.store.indexedFaces.addAll([id, suspended, retired]);
      createCache(useSingleton: true);
      await FilesDB.instance.queueMlEdits([id, suspended, retired]);
      await keys.recordIdentities({'reused': 'new'});
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);

      // Indexing can stop after invalidating caches but before replacing faces.
      Future<int> nextEdit() async {
        final requests = await getLocalGalleryFilesForMlIndexing();
        final edit = requests.singleWhere((item) => item.fileKey == id);
        expect(edit.replacesFaces, isTrue);
        return edit.pendingEditID!;
      }

      final first = await nextEdit();
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);
      expect(await nextEdit(), first);
      // A subsequent edit supersedes an in-flight replacement.
      await FilesDB.instance.queueMlEdits([id]);
      await FilesDB.instance.completeMlEdits([first]);
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);
      final retry = await nextEdit();
      expect(retry, isNot(first));
      await FilesDB.instance.completeMlEdits([retry]);
      expect(await FilesDB.instance.pendingEditIds(), {suspended});
      expect(await visibleGroupLengths(), [8, 8]);
    },
  );
}
