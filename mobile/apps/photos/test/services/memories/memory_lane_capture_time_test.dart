import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('correcting a capture date can revoke and restore a timeline', () async {
    await seedTimeline();
    await lane.init();
    expect(lane.readyPersonIds.value, contains(laneGroup));
    expect(await visibleGroupLengths(), [8, 8]);

    final db = FilesDB.instance;
    final original = (await db.getLocalFiles(['lane4'])).single;
    // Moving one photo leaves 2021 below the four-photo minimum.
    final lookup = api.store.pauseFaces = LookupGate();
    await correctLaneDate(DateTime.utc(2020, 5, 17).microsecondsSinceEpoch);
    await lookup.entered;
    expect(lane.readyPersonIds.value, isEmpty);
    expect(await visibleGroupLengths(), [0, 0]);
    await waitForLaneRefresh(lookup.resume, until: laneGroup);
    expect(lane.readyPersonIds.value, isEmpty);
    final disqualified = (await cache.getTimeline(laneGroup))!;
    expect(disqualified.isEligible, isFalse);
    expect(disqualified.entries, isEmpty);

    await correctLaneDate(original.creationTime!);
    expect(await visibleGroupLengths(waitFor: laneGroup), [8, 8]);
    expect(lane.readyPersonIds.value, contains(laneGroup));
  });
}
