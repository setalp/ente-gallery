import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'a same-year correction keeps today’s slot ahead of a future one',
    () async {
      await seedTimeline();
      await seedTimeline(group: 'next');
      await cache.updateMemoriesStripSchedule({'next'}, null);
      await lane.init();
      final before = (await cache.getCache()).memoriesStripSchedule;
      final next = before['next']!.beginShowingAt;
      expect(next, greaterThan(DateTime.now().microsecondsSinceEpoch));

      final lookup = api.store.pauseFaces = LookupGate();
      await correctLaneDate(DateTime.utc(2021, 5, 17).microsecondsSinceEpoch);
      await lookup.entered;
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);
      await waitForLaneRefresh(lookup.resume, until: laneGroup);

      final corrected = (await FilesDB.instance.getLocalFiles([
        'lane4',
      ])).single;
      final timeline = (await lane.getTimeline(laneGroup, isCluster: true))!;
      expect(
        timeline.entries.map((e) => e.creationTimeMicros),
        contains(corrected.captureWallClock),
      );
      expect(
        (await lane.getScheduledMemoriesStripTimeline())?.personId,
        laneGroup,
      );
      final after = (await cache.getCache()).memoriesStripSchedule;
      expect(
        after[laneGroup]?.beginShowingAt,
        before[laneGroup]!.beginShowingAt,
      );
      expect(after['next']?.beginShowingAt, next);

      // If the correction really removes a qualifying year, fill today's gap.
      api.store.processed.clear();
      final withdraw = api.store.pauseFaces = LookupGate();
      await correctLaneDate(DateTime.utc(2020, 5, 17).microsecondsSinceEpoch);
      await withdraw.entered;
      await waitForLaneRefresh(withdraw.resume, until: laneGroup);
      expect(
        (await lane.getScheduledMemoriesStripTimeline())?.personId,
        'next',
      );
    },
  );
}
