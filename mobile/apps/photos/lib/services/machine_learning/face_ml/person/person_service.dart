import "dart:async";
import "dart:convert";

import "package:computer/computer.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/entities_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/models/base/id.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/ml/face/detection.dart";
import 'package:photos/models/ml/face/face_with_embedding.dart';
import "package:photos/models/ml/face/person.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/entity_service.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/utils/face/face_thumbnail_cache.dart";
import "package:photos/utils/face_crop_util.dart";
import "package:sqlite_async/sqlite_async.dart";

typedef ManualPersonAssignmentResult = ({
  PersonEntity person,
  List<int> addedFileIds,
  List<int> alreadyAssignedFileIds,
});

class PersonService {
  final EntityService entityService;
  final MLDataDB faceMLDataDB;
  PersonService(this.entityService, this.faceMLDataDB);

  static PersonService? _instance;

  Future<List<PersonEntity>>? _cachedPersonsFuture;
  Map<String, PersonEntity>? _cachedPersonsById;
  int _personCacheGeneration = 0;

  static PersonService get instance {
    if (_instance == null) {
      throw Exception("PersonService not initialized");
    }
    return _instance!;
  }

  static bool get isInitialized => _instance != null;

  late Logger logger = Logger("PersonService");

  static void init(EntityService entityService, MLDataDB faceMLDataDB) {
    _instance = PersonService(entityService, faceMLDataDB);
  }

  void clearCache() => _invalidatePersonCache();

  void _invalidatePersonCache() {
    _cachedPersonsFuture = null;
    _cachedPersonsById = null;
    _personCacheGeneration++;
  }

  Future<List<PersonEntity>> getCertainPersons(List<String> ids) async {
    final entities = await entityService.getCertainEntities(
      EntityType.cgroup,
      ids,
    );
    return _recoverEdits(_decodePersonEntities({"entity": entities}));
  }

  Future<List<PersonEntity>> getPersons() async {
    final cached = _cachedPersonsFuture;
    if (cached != null) return cached;

    final load = _fetchAndCachePersons(_personCacheGeneration);
    _cachedPersonsFuture = load;
    try {
      return await load;
    } catch (_) {
      if (identical(_cachedPersonsFuture, load)) {
        _cachedPersonsFuture = null;
      }
      rethrow;
    }
  }

  Future<List<PersonEntity>> _fetchAndCachePersons(int generation) async {
    logger.finest("reading all persons from local db");
    final entities = await entityService.getEntities(EntityType.cgroup);
    final decoded = await Computer.shared().compute(
      _decodePersonEntities,
      param: {"entity": entities},
      taskName: "decode_person_entities",
    );
    final persons = await _recoverEdits(decoded);
    if (generation != _personCacheGeneration) {
      return getPersons();
    }
    _cachedPersonsById = {
      for (final person in persons) person.remoteID: person,
    };
    return persons;
  }

  static List<PersonEntity> _decodePersonEntities(Map<String, dynamic> param) {
    final entities = param["entity"] as List<LocalEntityData>;
    return entities
        .map(
          (e) => PersonEntity(e.id, PersonData.fromJson(json.decode(e.data))),
        )
        .toList();
  }

  Future<List<PersonEntity>> _recoverEdits(List<PersonEntity> persons) async {
    for (int i = persons.length - 1; i >= 0; i--) {
      if (persons[i].data.pendingEdit == null) continue;
      final updated = await _finishEdit(persons[i].remoteID, recovering: true);
      if (updated == null) {
        persons.removeAt(i);
      } else {
        persons[i] = updated;
      }
    }
    return persons;
  }

  Future<PersonEntity?> getPerson(String id) async {
    final row = await entityService.getEntity(EntityType.cgroup, id);
    if (row == null) return null;
    final data = PersonData.fromJson(json.decode(row.data));
    if (data.pendingEdit != null) return _finishEdit(id, recovering: true);
    return PersonEntity(id, data);
  }

  Future<Map<String, List<String>>> getRejectedFaceIDsByPerson() async {
    // A foreground rejection can advance the Rust epoch during a worker run.
    if (isProcessBg) clearCache();
    final persons = await getPersons();
    return {
      for (final person in persons)
        if (person.data.rejectedFaceIDs.isNotEmpty)
          person.remoteID: person.data.rejectedFaceIDs,
    };
  }

  Future<Map<String, PersonEntity>> getPersonsMap() async {
    final persons = await getPersons();
    return _cachedPersonsById ??
        {for (final person in persons) person.remoteID: person};
  }

  PendingPersonEdit _assignment(String clusterID, String? faceID) => (
    source: clusterID,
    faceID: faceID,
    destination: faceID == null ? clusterID : newClusterID(),
  );

  Future<PersonEntity> addPerson({
    required String name,
    required String clusterID,
    String? faceID,
    bool isHidden = false,
    bool isPinned = false,
    bool hideFromMemories = false,
    String? birthdate,
    bool isMe = false,
  }) async {
    final data = PersonData(
      name: name,
      pendingEdit: _assignment(clusterID, faceID),
      isHidden: isHidden,
      isPinned: isPinned,
      hideFromMemories: hideFromMemories,
      birthDate: birthdate,
      isMe: isMe,
    );
    final result = await entityService.addOrUpdate(
      EntityType.cgroup,
      data.toJson(),
    );
    _invalidatePersonCache();
    final person = await _finishEdit(result.id);
    if (person == null) throw StateError('Face group has changed');
    return person;
  }

  Future<void> addClusterToExistingPerson({
    required String personID,
    required String clusterID,
    String? faceID,
  }) async {
    // Verify the destination and record the edit before splitting any faces.
    String? destination;
    final current = await _edit(personID, (data, _) async {
      // Opening the picker can finish a pending merge before the retry.
      if (data.pendingEdit == null) {
        final cluster = faceID == null
            ? clusterID
            : await faceMLDataDB.getClusterIDForFaceID(faceID);
        if (cluster != null &&
            data.assigned.contains(cluster) &&
            (await faceMLDataDB.getPersonClusterIDs(
              personID,
            )).contains(cluster)) {
          destination = cluster;
          return null;
        }
      }
      final edit = data.pendingEdit ??= _assignment(clusterID, faceID);
      if (edit.source != clusterID ||
          edit.faceID != faceID ||
          edit.destination == null) {
        throw StateError('Person edit in progress');
      }
      destination = edit.destination;
      return data;
    }, allowPending: true);
    if (current == null || !current.data.assigned.contains(destination)) {
      throw StateError('Person or face group has changed');
    }
  }

  Future<void> removeFaceFromPerson(String faceID, String personID) =>
      _reject(personID, faceID: faceID);

  Future<void> removeClusterToPerson({
    required String personID,
    required String clusterID,
  }) => _reject(personID, clusterID: clusterID);

  Future<void> _reject(
    String personID, {
    String? clusterID,
    String? faceID,
  }) async {
    await _edit(personID, (data, _) async {
      if (data.pendingEdit case final pending?) {
        if (pending.destination != null ||
            pending.faceID != faceID ||
            (faceID == null && pending.source != clusterID)) {
          throw StateError('Person edit in progress');
        }
        return data;
      }
      final source =
          clusterID ?? await faceMLDataDB.getClusterIDForFaceID(faceID!);
      if (source == null ||
          !(await faceMLDataDB.getPersonClusterIDs(
            personID,
          )).contains(source)) {
        return null;
      }
      final rejected = faceID == null
          ? await faceMLDataDB.getFaceIDsForCluster(source)
          : [faceID];
      data.rejectedFaceIDs.addAll(rejected);
      if (rejected.contains(data.avatarFaceID)) data.avatarFaceID = null;
      data.pendingEdit = (source: source, faceID: faceID, destination: null);
      return data;
    }, allowPending: true);
  }

  Future<PersonEntity?> _finishEdit(
    String personID, {
    bool recovering = false,
  }) async {
    PendingPersonEdit? applied;
    bool created = false;
    final person = await _edit(personID, (data, tx) async {
      final pending = data.pendingEdit;
      if (pending == null) return null;
      final (:source, :faceID, :destination) = pending;
      data.pendingEdit = null;
      if (source == null) {
        return data.copyWith(assigned: [], manuallyAssigned: []);
      }
      if (destination != null) {
        created = data.assigned.isEmpty && data.manuallyAssigned.isEmpty;
        final faces = await faceMLDataDB.assignClusterToPerson(
          personID: personID,
          clusterID: destination,
          sourceClusterID: source,
          faceID: faceID,
        );
        if (faces != null) {
          await _removeCoveredManualAssignments(data, faces, tx);
          if (data.rejectedFaceIDs.isNotEmpty) {
            data.rejectedFaceIDs.removeWhere(faces.toSet().contains);
          }
        }
      } else {
        if (faceID != null) {
          if (await faceMLDataDB.getClusterIDForFaceID(faceID) == source) {
            await faceMLDataDB.moveFaceToCluster(faceID, newClusterID());
          }
          await checkRemoveCachedFaceIDForPersonOrClusterId(source);
        }
        if (faceID == null ||
            (await faceMLDataDB.getFaceIDsForCluster(source)).isEmpty) {
          await faceMLDataDB.removeClusterToPerson(
            personID: personID,
            clusterID: source,
          );
        }
        await checkRemoveCachedFaceIDForPersonOrClusterId(personID);
      }
      // A committed claim can lose its final detection before a retry.
      // Rust still owns the assignment even when the replay finds no faces.
      final clusters = await faceMLDataDB.getPersonClusterIDs(personID);
      // Keep the old assignments for the purge if the last group was removed.
      final updated = data.copyWith(assigned: clusters.toList());
      if (destination != null) {
        if (!clusters.contains(destination)) return updated;
        if (faceID != null) {
          await checkRemoveCachedFaceIDForPersonOrClusterId(source);
        }
      }
      applied = pending;
      return updated;
    }, allowPending: true);
    final edit = applied;
    if (edit == null || person == null) return person;
    final source = edit.source!;
    if (edit.destination == null || edit.faceID != null) {
      Bus.instance.fire(
        PeopleChangedEvent(
          type: PeopleEventType.removedFaceFromCluster,
          source: source,
          person: edit.destination == null ? person : null,
        ),
      );
    }
    // Retire the source of a split even if its new owner is still visible.
    final purgePerson =
        edit.destination == null || !person.data.canShowInMemories;
    if (purgePerson || edit.faceID != null) {
      await _purge(purgePerson ? personID : null, person.data, [
        source,
      ], defer: recovering);
    }
    if (edit.destination != null) {
      Bus.instance.fire(
        PeopleChangedEvent(
          type: created
              ? PeopleEventType.saveOrEditPerson
              : PeopleEventType.addedClusterToPerson,
          source: source,
          person: person,
        ),
      );
    }
    return person;
  }

  Future<void> deletePerson(String personID) async {
    await _edit(
      personID,
      (data, _) =>
          data..pendingEdit = (source: null, faceID: null, destination: null),
    );
  }

  Future<FaceWithoutEmbedding?> getCoverFace({
    required int fileID,
    String? personID,
    String? avatarFaceID,
    String? clusterID,
  }) async {
    final face = await faceMLDataDB.getCoverFaceForPerson(
      recentFileID: fileID,
      personID: personID,
      avatarFaceId: avatarFaceID,
      clusterID: clusterID,
    );
    if (face != null) return face;
    Set<String>? assignedIDs;
    if (avatarFaceID != null &&
        tryGetFileIdFromFaceId(avatarFaceID) == fileID &&
        tryParseFaceBoxFromFaceID(avatarFaceID) != null) {
      final faceClusterID = await faceMLDataDB.getClusterIDForFaceID(
        avatarFaceID,
      );
      final isAssigned =
          faceClusterID != null &&
          (personID != null
              ? (await faceMLDataDB.getPersonClusterIDs(
                  personID,
                )).contains(faceClusterID)
              : faceClusterID == clusterID);
      if (isAssigned) assignedIDs = {avatarFaceID};
    }
    assignedIDs ??=
        (personID != null
                ? await faceMLDataDB.getFaceIDsForPerson(personID)
                : await faceMLDataDB.getFaceIDsForCluster(clusterID!))
            .toSet();
    final candidates = [?avatarFaceID, ...assignedIDs];
    for (final faceID in candidates) {
      if (!assignedIDs.contains(faceID) ||
          tryGetFileIdFromFaceId(faceID) != fileID) {
        continue;
      }
      final box = tryParseFaceBoxFromFaceID(faceID);
      if (box == null) continue;
      return FaceWithoutEmbedding(
        faceID,
        fileID,
        0,
        Detection(box: box, landmarks: []),
        0,
      );
    }
    return null;
  }

  Future<PersonEntity> updateAvatar(PersonEntity p, EnteFile file) async {
    final FaceWithoutEmbedding? face = await getCoverFace(
      fileID: await OfflineFilesDB.instance.getOrCreateLocalIntId(
        file.localID!,
      ),
      personID: p.remoteID,
    );
    if (face == null) {
      throw Exception(
        "No face found for person ${p.remoteID} in file ${file.localID}",
      );
    }

    return updateAttributes(p.remoteID, avatarFaceId: face.faceID);
  }

  Future<PersonEntity> updateAttributes(
    String id, {
    String? name,
    String? avatarFaceId,
    bool? isHidden,
    bool? isPinned,
    bool? hideFromMemories,
    Object? birthDate = PersonData.unchanged,
    bool? isMe,
  }) async {
    bool purge = false;
    bool removedCurrentUser = false;
    final updatedPerson = (await _edit(id, (data, _) {
      purge = hideFromMemories == true && !data.hideFromMemories;
      removedCurrentUser = data.isMe && isMe == false;
      return data.copyWith(
        name: name,
        birthDate: birthDate,
        isMe: isMe,
        avatarFaceId: avatarFaceId,
        isHidden: isHidden,
        isPinned: isPinned,
        hideFromMemories: hideFromMemories,
      );
    }))!;
    final data = updatedPerson.data;
    if (removedCurrentUser) {
      // Keep the person's own Spotlights unless this edit also hides them.
      await memoriesCacheService.purgePersonFromMemoriesCache(
        data.canShowInMemories ? null : id,
        isCurrentUser: true,
        clusterIDs: data.canShowInMemories ? const [] : data.assigned,
      );
    } else if (purge) {
      await _purge(id, data, data.assigned, defer: true);
    }
    if (avatarFaceId != null) {
      await putFaceIdCachedForPersonOrCluster(id, avatarFaceId);
    }
    Bus.instance.fire(
      PeopleChangedEvent(
        type: PeopleEventType.saveOrEditPerson,
        person: updatedPerson,
        removedCurrentUser: removedCurrentUser,
      ),
    );
    return updatedPerson;
  }

  static Future<bool> _removeCoveredManualAssignments(
    PersonData data,
    Iterable<String> faces,
    SqliteWriteContext tx,
  ) async {
    if (data.manuallyAssigned.isEmpty) return false;
    final covered = faces.map(tryGetFileIdFromFaceId).toSet();
    covered.removeAll(
      await FilesDB.instance.pendingEditIds(data.manuallyAssigned, tx),
    );
    final before = data.manuallyAssigned.length;
    data.manuallyAssigned.removeWhere(covered.contains);
    return before != data.manuallyAssigned.length;
  }

  Future<void> reconcilePersonJoins(List<String> joinedClusters) async {
    if (joinedClusters.isNotEmpty) {
      await memoriesCacheService.purgePersonFromMemoriesCache(
        null,
        isCurrentUser: false,
        clusterIDs: joinedClusters,
      );
    }
    memoriesCacheService.queueUpdateCache();
    for (final person in await getPersons()) {
      if (person.data.manuallyAssigned.isEmpty) continue;
      await _edit(person.remoteID, (data, tx) async {
        if (data.pendingEdit != null) return null;
        final faces = await faceMLDataDB.getFaceIDsForPerson(person.remoteID);
        return await _removeCoveredManualAssignments(data, faces, tx)
            ? data
            : null;
      }, allowPending: true);
    }
  }

  Future<ManualPersonAssignmentResult> addManualFileAssignments({
    required String personID,
    required Set<int> fileIDs,
  }) async {
    final added = <int>[];
    final alreadyAssigned = <int>[];
    final person = (await _edit(personID, (data, tx) async {
      final pending = await FilesDB.instance.pendingEditIds(fileIDs, tx);
      final existing = pending.length == fileIDs.length
          ? const <int, Set<String>>{}
          : await faceMLDataDB.getFileIdToClusterIDSet(personID);
      final manual = data.manuallyAssigned.toSet();
      for (final id in fileIDs) {
        if (manual.contains(id) ||
            (existing.containsKey(id) && !pending.contains(id))) {
          alreadyAssigned.add(id);
        } else {
          added.add(id);
        }
      }
      if (added.isEmpty) return null;
      data.manuallyAssigned.addAll(added);
      return data;
    }))!;
    if (added.isNotEmpty) Bus.instance.fire(PeopleChangedEvent(person: person));
    return (
      person: person,
      addedFileIds: added,
      alreadyAssignedFileIds: alreadyAssigned,
    );
  }

  Future<void> removeManualFileAssignment(
    String personID,
    String localID,
  ) async {
    final id = await OfflineFilesDB.instance.getOrCreateLocalIntId(localID);
    final person = await _edit(
      personID,
      (data, _) => data.manuallyAssigned.remove(id) ? data : null,
    );
    if (person != null) Bus.instance.fire(PeopleChangedEvent(person: person));
  }

  // Always edit the latest row under SQLite's write lock. The background
  // engine can reconcile an automatic join during a foreground edit.
  Future<PersonEntity?> _edit(
    String id,
    FutureOr<PersonData?> Function(PersonData, SqliteWriteContext) change, {
    bool allowPending = false,
  }) async {
    PersonData? removed;
    var changed = false;
    final result = await entityService.write((tx) async {
      final row = await tx.getEntity(EntityType.cgroup, id);
      if (row == null) return null;
      final current = PersonData.fromJson(json.decode(row.data));
      if (current.pendingEdit != null && !allowPending) {
        throw StateError('Person edit in progress');
      }
      final data = await change(current, tx);
      if (data == null) return PersonEntity(id, current);
      changed = true;
      if (data.pendingEdit == null &&
          data.assigned.isEmpty &&
          data.manuallyAssigned.isEmpty) {
        await faceMLDataDB.ungroupPerson(id);
        await checkRemoveCachedFaceIDForPersonOrClusterId(id);
        await tx.deleteEntity(id);
        removed = current;
        return null;
      }
      await tx.saveEntity(EntityType.cgroup, data.toJson(), id: id);
      return PersonEntity(id, data);
    });
    if (changed) {
      _invalidatePersonCache();
      if (result?.data.pendingEdit != null) return _finishEdit(id);
      memoriesCacheService.queueUpdateCache();
    }
    if (removed case final data?) {
      await _purge(id, data, data.assigned, defer: allowPending);
      Bus.instance.fire(
        PeopleChangedEvent(source: id, removedCurrentUser: data.isMe),
      );
    }
    return result;
  }

  Future<void> _purge(
    String? id,
    PersonData data,
    List<String> clusters, {
    required bool defer,
  }) async {
    final purge = memoriesCacheService.purgePersonFromMemoriesCache(
      id,
      isCurrentUser: id != null && data.isMe,
      clusterIDs: clusters,
    );
    // A Memories refresh can itself load People and finish a pending edit.
    // Let its cache lock go before running the queued purge.
    if (!defer) return purge;
    unawaited(
      purge.catchError((Object e, StackTrace s) {
        logger.warning("Could not purge person from memories", e, s);
      }),
    );
  }
}
