import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('hiding the scheduled person promotes a verified future card', () async {
    final row = await entityService.addOrUpdate(EntityType.cgroup, {
      'name': 'Alex',
      'assigned': [laneGroup],
    });
    await seedTimeline(personId: row.id);
    await seedTimeline(group: 'next');
    await cache.updateMemoriesStripSchedule(
      {'next'},
      MemoryLaneSchedule(
        personID: row.id,
        isCluster: false,
        beginShowingAt: DateTime.now().microsecondsSinceEpoch,
      ),
    );
    await lane.init();
    expect((await lane.getScheduledMemoriesStripTimeline())?.personId, row.id);
    expect(
      (await cache.getCache()).memoriesStripSchedule.keys,
      contains('next'),
    );
    // The People page still has both timelines after hiding one on the strip.
    expect(lane.readyPersonIds.value, {row.id, 'next'});
    await waitForLaneRefresh(
      () => unawaited(
        PersonService.instance.updateAttributes(row.id, hideFromMemories: true),
      ),
    );
    expect((await lane.getScheduledMemoriesStripTimeline())?.personId, 'next');
    expect(lane.readyPersonIds.value, {row.id, 'next'});
  });
}
