import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'pinning a person during startup still loads unrelated groups',
    () async {
      await seedTimeline();
      final slot = await cache.getCurrentMemoriesStripSchedule();
      final alex = await entityService.addOrUpdate(EntityType.cgroup, {
        'name': 'Alex',
        'assigned': ['another'],
      });
      api.store.owners['another'] = alex.id;
      final scan = api.store.pauseScan = LookupGate();
      final startup = lane.init();
      await scan.entered;
      try {
        Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
        await pumpEventQueue();
        await PersonService.instance.updateAttributes(alex.id, isPinned: true);
        await pumpEventQueue();
      } finally {
        scan.resume();
      }
      await startup;
      expect(lane.hasReadyTimelineSync(laneGroup, isCluster: true), isTrue);
      expect(await cache.getCurrentMemoriesStripSchedule(), same(slot));
      expect(await visibleGroupLengths(), [8, 8]);
    },
  );
}
