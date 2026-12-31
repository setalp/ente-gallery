import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;
import 'package:photos/utils/face/face_thumbnail_cache.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'only a failed crop repair yields the current slot, keeping seen history',
    () async {
      await seedTimeline();
      const others = {'second', 'third'};
      for (final group in others) {
        await seedTimeline(group: group);
      }
      await cache.updateMemoriesStripSchedule(others, null);
      await cache.markScheduleCompletelySeen(
        (await cache.getCurrentMemoriesStripSchedule())!,
        (await cache.getTimeline(laneGroup))!,
      );
      final seen = (await cache.getCurrentMemoriesStripSchedule())!;
      expect(seen.lastCompletelySeenAt, isNotNull);

      final missing = api.store.faces[laneGroup]!
          .take(2)
          .map((id) => cachedFaceCropPath(id, false))
          .toList();
      for (final file in missing) {
        await file.delete();
      }
      // Hold the automatic repair until the full crops are available.
      final scan = api.store.pauseNextMembership = LookupGate();
      final startup = lane.init();
      await scan.entered;
      final repair = api.store.pauseNextMembership = LookupGate();
      scan.resume();
      await startup;
      await repair.entered;
      expect(lane.readyPersonIds.value, others);
      expect(await cache.getCurrentMemoriesStripSchedule(), same(seen));
      for (final file in missing) {
        await file.writeAsBytes([1]);
      }
      await waitForLaneRefresh(repair.resume);
      expect(await visibleGroupLengths(waitFor: laneGroup), [8, 8]);
      final current = (await cache.getCurrentMemoriesStripSchedule())!;
      expect(current.lastCompletelySeenAt, seen.lastCompletelySeenAt);
      expect(current.beginShowingAt, seen.beginShowingAt);

      Future<void> failCurrentCrop(String id) async {
        clearCachedFaceIDsForPersonsAndClusters(includeCrops: true);
        await cachedFaceCropPath(api.store.faces[id]!.last, false).delete();
        expect(await lane.getScheduledMemoriesStripTimeline(), isNull);
        await waitForLaneRefresh(() {});
      }

      // This time the crop remains unavailable after repair.
      final next = (await cache.getCache()).memoriesStripSchedule.keys
          .singleWhere(others.contains);
      await failCurrentCrop(laneGroup);
      expect(await visibleGroupLengths(waitFor: next), [8, 8]);
      final slots = (await cache.getCache()).memoriesStripSchedule;
      expect(slots[laneGroup]!.lastCompletelySeenAt, seen.lastCompletelySeenAt);
      const window = MemoryLaneSchedule.displayDuration;
      expect(
        slots[laneGroup]!.beginShowingAt - slots[next]!.beginShowingAt,
        window.inMicroseconds,
      );

      // A second failure must not overlap the still-unavailable future slot.
      await failCurrentCrop(next);
      final last = others.singleWhere((id) => id != next);
      expect(await visibleGroupLengths(waitFor: last), [8, 8]);
      final after = (await cache.getCache()).memoriesStripSchedule;
      expect(after[laneGroup], same(slots[laneGroup]));
      expect(after[last]!.beginShowingAt, slots[next]!.beginShowingAt);
      expect(
        after[next]!.beginShowingAt + window.inMicroseconds,
        lessThanOrEqualTo(after[last]!.beginShowingAt),
      );
    },
  );
}
