import 'package:flutter_test/flutter_test.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('clearing a birthday supersedes a pending timeline cutoff', () async {
    final row = await entityService.addOrUpdate(EntityType.cgroup, {
      'name': 'Alex',
      'assigned': [laneGroup],
    });
    final id = row.id;
    await seedTimeline(personId: id);
    await lane.init();
    expect((await lane.getTimeline(id))?.entries, hasLength(8));
    String? name;
    final scheduled = await lane.getScheduledMemoriesStripTimeline(
      onVerified: (person, _) => name = person?.data.name,
    );
    expect(scheduled?.personId, id);
    expect(name, 'Alex');

    Future<void> edit(String? date) async {
      await PersonService.instance.updateAttributes(id, birthDate: date);
    }

    final initial = (await cache.getComputeLogEntry(id))!;
    final lookup = api.store.pauseFaces = LookupGate();
    await edit('2022-01-01');
    await lookup.entered;
    await edit(null);
    await pumpEventQueue();
    await waitForLaneRefresh(lookup.resume, until: id);
    expect(
      (await PersonService.instance.getPerson(id))!.data.birthDate,
      isNull,
    );
    final log = await cache.getComputeLogEntry(id);
    expect(log, isNotNull);
    expect(log!.birthDate, isNull);
    expect(log.lastComputedMicros, greaterThan(initial.lastComputedMicros));
    expect((await lane.getTimeline(id))?.entries, hasLength(8));
  });
}
