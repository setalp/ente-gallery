import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';

import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'late covers and seen writes require the same slot and timeline',
    () async {
      await seedTimeline();
      final slot = (await cache.getCurrentMemoriesStripSchedule())!;
      final timeline = (await cache.getTimeline(laneGroup))!;
      expect(await cache.isCurrentSchedule(slot, timeline), isTrue);

      final replacement = timeline.copyWith(
        entries: timeline.entries.reversed.toList(),
      );
      await cache.upsertTimelineAndLog(
        replacement,
        (await cache.getComputeLogEntry(laneGroup))!,
        () => true,
      );
      expect(await cache.isCurrentSchedule(slot, timeline), isFalse);
      await cache.markScheduleCompletelySeen(slot, timeline);
      expect(await cache.getCurrentMemoriesStripSchedule(), same(slot));

      final next = MemoryLaneSchedule(
        personID: laneGroup,
        isCluster: true,
        beginShowingAt: slot.beginShowingAt + 1,
      );
      expect(
        await cache.updateMemoriesStripSchedule({'missing'}, null),
        isFalse,
      );
      expect(
        await cache.updateMemoriesStripSchedule(
          {},
          next,
          isCurrent: (_) => false,
        ),
        isFalse,
      );
      expect(await cache.getCurrentMemoriesStripSchedule(), same(slot));
      expect(await cache.updateMemoriesStripSchedule({}, next), isTrue);
      expect(await cache.isCurrentSchedule(slot, replacement), isFalse);
      await cache.markScheduleCompletelySeen(slot, replacement);
      expect(await cache.getCurrentMemoriesStripSchedule(), same(next));
    },
  );
}
