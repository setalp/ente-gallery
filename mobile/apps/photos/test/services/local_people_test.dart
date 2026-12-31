import 'dart:io';

import 'package:computer/computer.dart';
import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/local_organization_db.dart';
import 'package:photos/db/ml/db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/events/tab_changed_event.dart';
import 'package:photos/main.dart' as app show isProcessBg;
import 'package:photos/models/file/file.dart';
import 'package:photos/models/home_tab.dart';
import 'package:photos/models/memories/memories_cache.dart';
import 'package:photos/models/memories/people_memory.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/services/machine_learning/face_ml/face_clustering/graph_face_clustering.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';
import 'package:photos/services/machine_learning/ml_run_control.dart';
import 'package:photos/services/magic_cache_service.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/src/rust/api/ml_db_api.dart'
    show GraphClustering, MlDbError, MlStore, RegroupPolicy;
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/utils/cache_util.dart';
import 'package:photos/utils/face/face_thumbnail_cache.dart';
import 'package:photos/utils/ml_util.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'memories/memories_fixture.dart' show LookupGate;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'names, merged groups and manual tags use local IDs after a reload',
    () async {
      final previous = PathProviderPlatform.instance;
      final directory = await Directory.systemTemp.createTemp('local_people_');
      PathProviderPlatform.instance = _Paths(directory.path);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      ServiceLocator.instance
        ..prefs = prefs
        ..localSettings = LocalSettings(prefs);
      await localSettings.setLocalGalleryMLConsent(true);
      final api = _Api();
      EntePhotosRust.initMock(api: api);
      await Computer.shared().turnOn(workersCount: 1);
      final db = await FilesDB.instance.sqliteAsyncDB;
      addTearDown(() async {
        await Computer.shared().turnOff();
        await db.close();
        await (await OfflineFilesDB.instance.asyncDB).close();
        PathProviderPlatform.instance = previous;
        await directory.delete(recursive: true);
      });
      await db.executeBatch(
        "INSERT INTO files (local_id, creation_time, title, modification_time, file_type) "
        "VALUES (?, 1000000, 'photo.jpg', 0, 0)",
        [
          ['a'],
          ['b'],
          ['c'],
        ],
      );
      final keys = OfflineFilesDB.instance;
      final ids = await keys.ensureLocalIntIds(['a', 'b']);
      await keys.recordIdentities({'a': 'image', 'b': 'original'});
      // Temporary loss of access never assigns a fresh key.
      expect(await keys.recordIdentities({'a': 'image'}), isEmpty);
      expect(await keys.getLocalIntIdsForLocalIds(['a', 'b']), ids);
      api.store.id = ids['a']!;
      // An edited photo retains the previous face rows until both models run.
      final cacheFile = File('${directory.path}/cache/magic_cache_offline');
      // A transient I/O failure must not poison subsequent cache reads.
      final unreadable = await Directory(
        cacheFile.path,
      ).create(recursive: true);
      await expectLater(magicCacheService.getMagicCache(), throwsException);
      await unreadable.delete();
      await cacheFile.writeAsString(
        MagicCache.encodeListToJson([MagicCache('Pets', ids.values.toList())]),
      );
      final cached = (await magicCacheService.getMagicCache()).single;
      // A tab refresh must defer to the engine already invalidating edits.
      const channel = MethodChannel('io.ente.photos.platform/process_lock');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final attempts = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'processLock.tryAcquire') return null;
        attempts.add(call.arguments['operation'] as String);
        return false;
      });
      const updateKey = 'last_magic_cache_update_time_offline';
      final now = DateTime.now().millisecondsSinceEpoch;
      await prefs.setInt(updateKey, now);
      expect(magicCacheService.changedSince(0), isFalse);
      final searchTab = TabChangedEvent(
        searchTabIndex,
        TabChangedEventSource.pageView,
      );
      Bus.instance.fire(searchTab);
      await Future<void>.delayed(Duration.zero);
      expect(attempts, isEmpty);
      await prefs.remove(updateKey);
      Bus.instance.fire(searchTab);
      await Future<void>.delayed(Duration.zero);
      expect(attempts, ['discover']);
      messenger.setMockMethodCallHandler(channel, null);
      final otherEngine = MagicCacheService(prefs);
      await otherEngine.getMagicCache();
      await FilesDB.instance.queueMlEdits([api.store.id]);
      // A failed atomic rename must leave the pending edit and cache intact.
      await expectLater(
        FilesDB.instance.invalidatePendingEdits(
          (_) => writeToJsonFile(cacheFile.parent.path, [
            cached,
          ], MagicCache.encodeListToJson),
        ),
        throwsException,
      );
      expect(await FilesDB.instance.hasPendingEdits(), isTrue);
      final search = SearchService.instance;
      // An edit must be invisible to semantic queries even while ML is paused.
      expect((await search.getSemanticMatches(cached.fileLocalIntIDs)).keys, [
        ids['b'],
      ]);
      expect((await search.getFilesForLocalIntIds(ids.values)).length, 2);
      api.store.failDelete = true;
      await expectLater(getLocalGalleryFilesForMlIndexing(), throwsStateError);
      expect(await FilesDB.instance.hasPendingEdits(), isTrue);
      api.store.failDelete = false;
      final queued = await getLocalGalleryFilesForMlIndexing();
      expect(await search.getSemanticMatches([api.store.id]), isEmpty);
      expect((await magicCacheService.getMagicCache()).single.fileLocalIntIDs, [
        ids['b'],
      ]);
      expect(
        MagicCache.decodeJsonToList(
          await cacheFile.readAsString(),
        ).single.fileLocalIntIDs,
        [ids['b']],
      );
      final edited = queued.singleWhere((item) => item.fileKey == ids['a']);
      expect(edited.shouldRunFaces && edited.shouldRunClip, isTrue);
      expect(edited.replacesFaces, isTrue);
      await FilesDB.instance.completeMlEdits([edited.pendingEditID!]);
      expect(await FilesDB.instance.hasPendingEdits(), isFalse);
      // A prune is visible on resume without resetting the full rebuild timer.
      expect(magicCacheService.changedSince(0), isTrue);
      expect(magicCacheService.lastMagicCacheUpdateTime, 0);
      final workerTime = prefs.getInt(
        'last_magic_cache_background_update_time_offline',
      )!;
      app.isProcessBg = false;
      expect(otherEngine.changedSince(workerTime - 1), isTrue);
      // A second prune on a disk miss must not restore the first edited ID.
      await cacheFile.delete();
      await FilesDB.instance.queueMlEdits([ids['b']!]);
      await FilesDB.instance.invalidatePendingEdits(
        otherEngine.removeEditedFiles,
      );
      expect(otherEngine.changedSince(workerTime), isFalse);
      app.isProcessBg = true;
      expect(await FilesDB.instance.hasPendingEdits(), isFalse);
      expect(await cacheFile.exists(), isFalse);
      final remaining = await otherEngine.getMagicCache();
      expect(remaining.expand((cache) => cache.fileLocalIntIDs), isEmpty);
      PersonService.init(EntityService(), MLDataDB.instance);
      final people = PersonService.instance;
      final me = await people.addPerson(
        name: 'Alex',
        clusterID: 'first',
        isMe: true,
      );
      await expectLater(
        people.addPerson(name: 'Other', clusterID: 'second', isMe: true),
        throwsStateError,
      );
      // A replacement finishes while the manual tag waits for the writer.
      await FilesDB.instance.queueMlEdits([api.store.id]);
      final gate = LookupGate();
      final writer = db.writeTransaction((tx) async {
        await gate.wait();
        api.store.facesIndexed = false;
        await tx.execute('DELETE FROM pending_ml_edits');
      });
      await gate.entered;
      final tagging = people.addManualFileAssignments(
        personID: me.remoteID,
        fileIDs: {api.store.id},
      );
      await pumpEventQueue();
      gate.resume();
      await writer;
      expect((await tagging).addedFileIds, [api.store.id]);
      api.store.facesIndexed = true;
      await people.addClusterToExistingPerson(
        personID: me.remoteID,
        clusterID: 'second',
      );
      expect((await people.getPersons()).single.data.manuallyAssigned, isEmpty);
      final tagged = await people.addManualFileAssignments(
        personID: me.remoteID,
        fileIDs: ids.values.toSet(),
      );
      expect(tagged.addedFileIds, [ids['b']]);
      expect(tagged.alreadyAssignedFileIds, [ids['a']]);
      // Old detections cannot prevent or undo a manual tag during an edit.
      await FilesDB.instance.queueMlEdits([ids['a']!]);
      final added = await people.addManualFileAssignments(
        personID: me.remoteID,
        fileIDs: {ids['a']!},
      );
      expect(added.addedFileIds, [ids['a']]);
      await people.reconcilePersonJoins([]);
      expect(
        (await people.getPersons()).single.data.manuallyAssigned,
        unorderedEquals(ids.values),
      );
      await FilesDB.instance.invalidatePendingEdits((_) async {});
      // A background engine and overlapping foreground edits must compose.
      final background = PersonService(EntityService(), MLDataDB.instance);
      await Future.wait([
        background.reconcilePersonJoins(['loose']),
        people.updateAttributes(
          me.remoteID,
          isPinned: true,
          birthDate: '2000-01-02',
        ),
        people.updateAttributes(me.remoteID, name: 'Taylor'),
      ]);
      people.clearCache();
      final saved = (await people.getPersons()).single;
      expect(saved.data.manuallyAssigned, [ids['b']]);
      expect(saved.data.isMe, isTrue);
      expect(saved.data.isPinned, isTrue);
      expect(saved.data.birthDate, '2000-01-02');
      expect(saved.data.name, 'Taylor');
      expect(saved.data.assigned, unorderedEquals(['first', 'second']));
      final results = await search.getAllFace(null);
      expect(results.single.name(), 'Taylor');
      expect(
        results.single.resultFiles().map((file) => file.localID),
        unorderedEquals(['a', 'b']),
      );
      // An edit during either lookup hides only the inferred match.
      final editing = _EditDuringLookup(FilesDB.instance.queueMlEdits);
      expect((await editing.getFilesForPerson(saved)).single.localID, 'b');
      await FilesDB.instance.invalidatePendingEdits((_) async {});
      final refreshed = await editing.getAllFace(null);
      expect(refreshed.single.resultFiles().single.localID, 'b');
      expect(await search.getClusterFilesForPersonID(saved.remoteID), isEmpty);
      expect((await search.getFilesForPerson(saved)).single.localID, 'b');
      final pending = await search.getAllFace(null);
      expect(pending.single.resultFiles().single.localID, 'b');
      // Completing the edit during resolution cannot revive the old match.
      final completing = _EditDuringLookup((_) async {
        api.store.facesIndexed = false;
        await FilesDB.instance.invalidatePendingEdits((_) async {});
      });
      expect((await completing.getFilesForPerson(saved)).single.localID, 'b');
      api.store.facesIndexed = true;
      Future<List<EnteFile>> clusterFiles(SearchService service) async =>
          (await service.localFaceFiles('second', 0, 2000000)).files;
      expect((await clusterFiles(search)).single.localID, 'a');
      await FilesDB.instance.queueMlEdits([api.store.id]);
      expect(
        await completing.getClusterFilesForPersonID(saved.remoteID),
        isEmpty,
      );
      api.store.facesIndexed = true;
      await FilesDB.instance.queueMlEdits([api.store.id]);
      expect(await clusterFiles(completing), isEmpty);
      api.store.facesIndexed = true;
      // An indexed copy stays untagged until the move receipt is verified.
      final destination = await keys.getOrCreateLocalIntId('c');
      final organization = LocalOrganizationService(
        db: LocalOrganizationDB.instance,
        resolveIdentities: (_) async => {'c': 'copy'},
      );
      addTearDown(organization.db.close);
      const moved = CompletedFolderMove('key', 'b', 'original', 'c', 'copy');
      await organization.applyCompletedMoves([moved], keys: keys);
      people.clearCache();
      expect((await people.getPersons()).single.data.manuallyAssigned, [
        ids['b'],
      ]);
      expect(await keys.getLocalIdsForIntIds([destination]), isEmpty);
      expect(await keys.getOrCreateLocalIntId('c'), ids['b']);
      // A confirmed replacement cannot inherit the previous file's tags.
      await keys.recordIdentities({'b': 'different'});
      final replacementID = await keys.getOrCreateLocalIntId('b');
      expect(replacementID, isNot(ids['b']));
      await people.removeManualFileAssignment(me.remoteID, 'c');
      expect(await organization.applyCompletedMoves([moved], keys: keys), [
        'key',
      ]);
      expect((await people.getPersons()).single.data.manuallyAssigned, isEmpty);
      final sam = await people.updateAttributes(
        me.remoteID,
        name: 'Sam',
        isMe: false,
        birthDate: null,
      );
      expect(sam.data.birthDate, isNull);
      expect((await people.getPersons()).single.data.isMe, isFalse);
      final renamed = await search.getPersonSearchResults('saM');
      expect(renamed.single.resultFiles().single.localID, 'a');
      expect(await search.getPersonSearchResults('Taylor'), isEmpty);

      final first = '${api.store.id}_first';
      final second = '${api.store.id}_second';
      await people.updateAttributes(me.remoteID, isMe: true);
      await people.addManualFileAssignments(
        personID: me.remoteID,
        fileIDs: {replacementID},
      );
      expect(await background.getRejectedFaceIDsByPerson(), isEmpty);
      await people.removeClusterToPerson(
        personID: me.remoteID,
        clusterID: 'first',
      );
      expect((await people.getRejectedFaceIDsByPerson())[me.remoteID], [first]);
      expect((await background.getRejectedFaceIDsByPerson())[me.remoteID], [
        first,
      ]);
      api.store.covers.addAll({'second': second, me.remoteID: second});
      api.store.failAfterSplit = true;
      await expectLater(
        people.removeFaceFromPerson(second, me.remoteID),
        throwsStateError,
      );
      final splitID = api.store.clusters[second];
      expect(splitID, isNot('second'));
      // Restart after the ML write but before completing the entity update.
      final restarted = PersonService(EntityService(), MLDataDB.instance);
      expect((await restarted.getRejectedFaceIDsByPerson())[me.remoteID], [
        first,
        second,
      ]);
      expect(api.store.clusters[second], splitID);
      expect(api.store.assignments, isEmpty);
      expect(
        (await restarted.getPerson(me.remoteID))!.data.pendingEdit,
        isNull,
      );
      expect(api.store.covers, isEmpty);
      expect((await people.getPersons()).single.data.manuallyAssigned, [
        replacementID,
      ]);
      await people.removeManualFileAssignment(me.remoteID, 'b');
      expect(await people.getPersons(), isEmpty);

      // A stale destination cannot split a face from its unnamed group.
      await expectLater(
        people.addClusterToExistingPerson(
          personID: me.remoteID,
          clusterID: 'first',
          faceID: first,
        ),
        throwsStateError,
      );
      expect(api.store.clusters[first], 'first');
      api.store.covers['first'] = first;
      final split = Bus.instance.on<PeopleChangedEvent>().firstWhere(
        (event) =>
            event.type == PeopleEventType.removedFaceFromCluster &&
            event.source == 'first' &&
            event.person == null,
      );
      final replacement = await people.addPerson(
        name: 'Alex',
        clusterID: 'first',
        faceID: first,
        hideFromMemories: true,
        isMe: true,
      );
      await split;
      expect(api.store.covers, isEmpty);
      // An interrupted merge must finish once, retaining the generated ID.
      Future<void> merge() => people.addClusterToExistingPerson(
        personID: replacement.remoteID,
        clusterID: splitID!,
        faceID: second,
      );
      api.store.failAfterAssignment = true;
      await expectLater(merge(), throwsStateError);
      final target = api.store.clusters[second]!;
      expect(target, isNot(splitID));
      expect(api.store.assignments[target], replacement.remoteID);

      // Recovery must also invalidate the old unnamed memory and notify listeners.
      final cache = MemoriesCache(
        toShowMemories: [],
        peopleShownLogs: [
          PeopleShownLog('cluster:$splitID', PeopleMemoryType.spotlight, 1),
        ],
        clipShownLogs: [],
        tripsShownLogs: [],
        specialShownLogs: [],
        baseLocations: [],
      );
      final file = File('${directory.path}/cache/memories_cache_offline');
      await file.create(recursive: true);
      await file.writeAsString(MemoriesCache.encodeToJsonString(cache));
      final purged = Bus.instance.on<MemoriesChangedEvent>().first;
      final merged = Bus.instance.on<PeopleChangedEvent>().firstWhere(
        (event) =>
            event.type == PeopleEventType.addedClusterToPerson &&
            event.source == splitID,
      );
      final recovered = await restarted.getPerson(replacement.remoteID);
      expect(recovered!.data.assigned, contains(target));
      expect((await merged).person?.remoteID, replacement.remoteID);
      await purged;
      expect(
        MemoriesCache.decodeFromJsonString(
          await file.readAsString(),
        ).peopleShownLogs,
        isEmpty,
      );
      expect(api.store.clusters[second], target);

      // The picker reloads the person (completing recovery) before retrying.
      final repeated = <PeopleChangedEvent>[];
      final listener = Bus.instance.on<PeopleChangedEvent>().listen(
        repeated.add,
      );
      await merge();
      await people.addClusterToExistingPerson(
        personID: replacement.remoteID,
        clusterID: target,
      );
      await Future<void>.delayed(Duration.zero);
      await listener.cancel();
      expect(repeated, isEmpty);
      expect(api.store.clusters[second], target);

      // Clustering moved this detection after the picker opened.
      final stale = '${api.store.id}_stale';
      api.store.clusters[stale] = 'new';
      Future<void> assignStale() => people.addClusterToExistingPerson(
        personID: replacement.remoteID,
        clusterID: 'old',
        faceID: stale,
      );
      await expectLater(assignStale(), throwsStateError);
      expect(api.store.clusters[stale], 'new');

      // Reindexing may drop a detection before the atomic claim.
      api.store.clusters.remove(stale);
      await expectLater(assignStale(), throwsStateError);
      expect(
        (await restarted.getPerson(replacement.remoteID))!.data.pendingEdit,
        isNull,
      );
      expect(api.store.clusters, isNot(contains(stale)));
      // Reindex between reading the cluster and committing a rejection.
      api.store.clusters[stale] = target;
      api.store.dropBeforeSplit = true;
      await people.removeFaceFromPerson(stale, replacement.remoteID);
      expect(api.store.clusters, isNot(contains(stale)));
      expect(api.store.assignments[target], replacement.remoteID);

      // Retrying directly after an interrupted rejection completes it once.
      final source = api.store.clusters[first]!;
      api.store.failAfterSplit = true;
      await expectLater(
        people.removeFaceFromPerson(first, replacement.remoteID),
        throwsStateError,
      );
      await people.removeFaceFromPerson(first, replacement.remoteID);
      expect(api.store.assignments, isNot(contains(source)));
      await people.removeFaceFromPerson(first, replacement.remoteID);
      final person = await people.getPerson(replacement.remoteID);
      expect(person!.data.rejectedFaceIDs.where((id) => id == first), [first]);
      await people.removeFaceFromPerson(second, replacement.remoteID);
      expect(await people.getPersons(), isEmpty);

      // An interrupted reset cannot leave an invisible 'Me' after restart.
      final reset = await people.addPerson(
        name: 'Taylor',
        clusterID: api.store.clusters[first]!,
        isMe: true,
      );
      api.store.failAfterReset = true;
      await expectLater(people.deletePerson(reset.remoteID), throwsStateError);
      expect(await restarted.getPerson(reset.remoteID), isNull);
      final updated = await people.addPerson(
        name: 'Sam',
        clusterID: api.store.clusters[second]!,
        isMe: true,
      );
      expect(updated.data.isMe, isTrue);
      // Rust committed the claim, then reindexing removed its last detection.
      final group = api.store.clusters[first]!;
      api.store.failAfterAssignment = true;
      await expectLater(
        people.addClusterToExistingPerson(
          personID: updated.remoteID,
          clusterID: group,
        ),
        throwsStateError,
      );
      api.store.clusters.remove(first);
      final recoveredGroup = await restarted.getPerson(updated.remoteID);
      expect(recoveredGroup!.data.assigned, contains(group));
      expect(recoveredGroup.data.pendingEdit, isNull);
      await people.deletePerson(updated.remoteID);
      expect(await people.getPersons(), isEmpty);
      expect(api.store.assignments, isEmpty);
      expect(await keys.recordIdentities({'a': 'replaced'}), {'a'});
      expect(await keys.getLocalIdsForIntIds([ids['a']!]), isEmpty);
      expect(await keys.getOrCreateLocalIntId('a'), isNot(ids['a']));

      final events = Bus.instance.on<PeopleChangedEvent>();
      Future<PeopleEventType> place(int joins) async {
        api.store.personJoins = joins;
        final placed = events.first;
        await GraphFaceClustering(MLDataDB.instance).cluster(
          regroup: RegroupPolicy.never,
          caughtUp: true,
          control: MlRunControl(),
          loadFileIDs: () async => [api.store.id],
          loadRejectedFaces: () async => {},
        );
        final event = await placed;
        expect(event.mayHavePersonJoins, joins > 0);
        return event.type;
      }

      Future<PeopleEventType> resume() async {
        final resumed = events.first;
        GraphFaceClustering.refreshCoversIfChangedSince(0);
        return (await resumed).type;
      }

      expect(await place(0), PeopleEventType.defaultType);
      expect(await resume(), PeopleEventType.defaultType);
      // Rust drops the absorbed group's cover. Other covers stay in memory.
      api.store.covers.addAll({'loose': first, 'kept': second});
      expect(await checkUsedFaceIDForPersonOrClusterId('loose'), first);
      expect(await checkUsedFaceIDForPersonOrClusterId('kept'), second);
      api.store.covers.clear();
      app.isProcessBg = false;
      expect(await place(1), PeopleEventType.defaultType);
      expect(await checkUsedFaceIDForPersonOrClusterId('loose'), isNull);
      expect(await checkUsedFaceIDForPersonOrClusterId('kept'), second);
      app.isProcessBg = true;
      expect(await place(0), PeopleEventType.defaultType);
      expect(await resume(), PeopleEventType.defaultType);
      expect(await checkUsedFaceIDForPersonOrClusterId('kept'), isNull);

      // The join is committed even if purging the source memory fails.
      await file.delete();
      await Directory(file.path).create();
      expect(await place(1), PeopleEventType.defaultType);
    },
  );
}

class _EditDuringLookup extends SearchService {
  _EditDuringLookup(this.edit) : super(FilesDB.instance);

  final Future<void> Function(Iterable<int>) edit;

  @override
  Future<Map<int, EnteFile>> getFilesForLocalIntIds(
    Iterable<int> fileIds, {
    int? start,
    int? end,
    bool? asc,
  }) async {
    await edit(fileIds);
    return super.getFilesForLocalIntIds(
      fileIds,
      start: start,
      end: end,
      asc: asc,
    );
  }
}

class _Api extends Fake implements EntePhotosRustApi {
  final store = _Store();

  @override
  Future<MlStore> crateApiMlDbApiMlStoreOpen({required String path}) async =>
      store;
}

class _Store extends Fake implements MlStore {
  late int id;
  bool failAfterSplit = false;
  bool dropBeforeSplit = false;
  bool failAfterAssignment = false;
  bool failAfterReset = false;
  bool facesIndexed = true;
  int personJoins = 0;

  @override
  Future<BigInt> clusterMutationEpoch() async => BigInt.zero;

  @override
  Future<GraphClustering> clusterFacesByGraph({
    required Int64List fileIds,
    required RegroupPolicy regroup,
    bool? caughtUp,
    BigInt? expectedEpoch,
    required Map<String, List<String>> rejectedFaces,
  }) async => GraphClustering.updated(
    newFaces: 1,
    joinedExisting: 1,
    newGroups: 0,
    loneFaces: 0,
    personJoins: personJoins,
    personJoinFaces: personJoins,
    joinedClusters: [if (personJoins > 0) 'loose'],
    elapsedMs: 1,
  );

  @override
  Future<Set<String>> getPersonClusterIds({required String personId}) async => {
    for (final entry in assignments.entries)
      if (entry.value == personId) entry.key,
  };

  @override
  Future<Map<int, int>> faceIndexedFileIds({
    required int minimumMlVersion,
  }) async => {id: minimumMlVersion};

  @override
  Future<Map<int, int>> clipIndexedFileWithVersion() async => {};

  bool failDelete = false;

  @override
  Future<void> deleteClip({required Int64List fileIds}) async {
    expect(fileIds.single.toInt(), id);
    if (failDelete) throw StateError('ML unavailable');
  }

  final assignments = <String, String>{};
  final covers = <String, String>{};
  late final clusters = {'${id}_first': 'first', '${id}_second': 'second'};

  @override
  Future<List<String>> getFaceIdsForCluster({
    required String clusterId,
  }) async =>
      clusters.keys.where((face) => clusters[face] == clusterId).toList();

  @override
  Future<String?> getClusterIdForFaceId({required String faceId}) async =>
      clusters[faceId];

  @override
  Future<void> forceUpdateClusterIds({
    required Map<String, String> faceIdToClusterId,
  }) async {
    final face = faceIdToClusterId.keys.single;
    if (dropBeforeSplit) {
      clusters.remove(face);
      dropBeforeSplit = false;
    }
    if (!clusters.containsKey(face)) {
      throw const MlDbError.staleClusteringRun(message: 'Detection removed');
    }
    clusters.addAll(faceIdToClusterId);
    if (failAfterSplit) {
      failAfterSplit = false;
      throw StateError('Interrupted face split');
    }
  }

  @override
  Future<Set<String>> getFaceIdsForPerson({required String personId}) async => {
    for (final face in clusters.entries)
      if (assignments[face.value] == personId) face.key,
  };

  @override
  Future<void> removeClusterToPerson({
    required String personId,
    required String clusterId,
  }) async {
    assignments.remove(clusterId);
  }

  @override
  Future<void> ungroupPerson({required String personId}) async {
    assignments.removeWhere((_, owner) => owner == personId);
    if (failAfterReset) {
      failAfterReset = false;
      throw StateError('Interrupted reset');
    }
  }

  @override
  Future<String?> getFaceIdUsedForPersonOrCluster({
    required String personOrClusterId,
  }) async => covers[personOrClusterId];

  @override
  Future<void> removeFaceIdCachedForPersonOrCluster({
    required String personOrClusterId,
  }) async {
    covers.remove(personOrClusterId);
  }

  @override
  Future<List<String>> assignClusterToPerson({
    required String personId,
    required String clusterId,
    required String sourceClusterId,
    String? faceId,
  }) async {
    if (faceId == null && !clusters.containsValue(clusterId)) {
      throw const MlDbError.staleClusteringRun(message: 'Empty cluster');
    }
    if (faceId != null && clusters[faceId] != clusterId) {
      if (clusters[faceId] != sourceClusterId) {
        throw const MlDbError.staleClusteringRun(message: 'Group changed');
      }
      clusters[faceId] = clusterId;
    }
    assignments[clusterId] = personId;
    if (failAfterAssignment) {
      failAfterAssignment = false;
      throw StateError('Interrupted assignment');
    }
    return getFaceIdsForCluster(clusterId: clusterId);
  }

  @override
  Future<Map<String, String>> getClusterIdToPersonId() async => assignments;

  @override
  Future<Map<int, Set<String>>> getFileIdToClusterIds() async => {
    id: assignments.keys.toSet(),
  };

  @override
  Future<Map<int, Set<String>>> getFileIdToClusterIdSetForCluster({
    required Set<String> clusterIds,
  }) async => facesIndexed ? {id: clusterIds} : {};

  @override
  Future<Map<int, Set<String>>> getFileIdToClusterIdSet({
    required String personId,
  }) async => facesIndexed ? getFileIdToClusterIds() : {};
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
