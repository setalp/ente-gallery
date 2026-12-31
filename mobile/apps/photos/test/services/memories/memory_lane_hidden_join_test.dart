import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'a late regroup cannot schedule a cluster merged into a hidden person',
    () async {
      await seedTimeline();
      final person = await entityService.addOrUpdate(EntityType.cgroup, {
        'name': 'Alex',
        'assigned': ['original'],
        'hideFromMemories': true,
      });
      api.store.owners['original'] = person.id;
      await waitForLaneRefresh(() => unawaited(lane.init()), until: person.id);
      expect(
        (await lane.getScheduledMemoriesStripTimeline())?.entries,
        hasLength(8),
      );

      final scan = api.store.pauseScan = LookupGate();
      Bus.instance.fire(
        PeopleChangedEvent(type: PeopleEventType.regroupedFaces),
      );
      await scan.entered;
      await entityService.addOrUpdate(EntityType.cgroup, {
        'name': 'Alex',
        'assigned': ['original', laneGroup],
        'hideFromMemories': true,
      }, id: person.id);
      api.store.owners[laneGroup] = person.id;
      PersonService.instance.clearCache();
      final merged = await PersonService.instance.getPerson(person.id);
      expect(merged!.data.hideFromMemories, isTrue);
      api.store.processed.clear();
      await waitForLaneRefresh(
        () => Bus.instance.fire(
          PeopleChangedEvent(
            type: PeopleEventType.addedClusterToPerson,
            person: merged,
            source: laneGroup,
          ),
        ),
        until: person.id,
      );
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);

      // The interrupted scan must recheck the receiving person.
      api.store.processed.clear();
      await waitForLaneRefresh(scan.resume, until: person.id);
      expect(await lane.getScheduledMemoriesStripTimeline(), isNull);
    },
  );
}
