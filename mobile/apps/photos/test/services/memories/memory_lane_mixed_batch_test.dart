import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('a mixed metadata batch only recomputes the corrected group', () async {
    await seedTimeline();
    await seedTimeline(group: 'other');
    await cache.updateMemoriesStripSchedule({'other'}, null);
    // Match the fixture's local midnight even outside UTC.
    final db = await FilesDB.instance.sqliteAsyncDB;
    await db.execute(
      "UPDATE files SET creation_time=? WHERE local_id='other4'",
      [DateTime(2021, 3, 5).microsecondsSinceEpoch],
    );
    await lane.init();
    final other = await OfflineFilesDB.instance.getOrCreateLocalIntId('other4');
    final lookup = api.store.pauseFaces = LookupGate();
    await correctLaneDate(
      DateTime.utc(2021, 5, 17).microsecondsSinceEpoch,
      sizeOnly: 'other4',
    );
    await lookup.entered;
    await waitForLaneRefresh(lookup.resume, until: laneGroup);
    expect(api.store.faceLookups, isNot(contains(other)));
    expect(api.store.processed, [laneGroup]);
    expect(lane.readyPersonIds.value, {laneGroup, 'other'});
  });
}
