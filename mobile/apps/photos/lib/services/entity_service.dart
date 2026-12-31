import 'dart:convert';

import "package:crypto/crypto.dart";
import "package:photos/db/entities_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/local_entity_data.dart";
import "package:sqlite_async/sqlite_async.dart";

class EntityService {
  final FilesDB _db = FilesDB.instance;

  Future<T> write<T>(Future<T> Function(SqliteWriteContext) change) async {
    return (await _db.sqliteAsyncDB).writeTransaction(change);
  }

  Future<List<LocalEntityData>> getCertainEntities(
    EntityType type,
    List<String> ids,
  ) async {
    return await _db.getCertainEntities(type, ids);
  }

  Future<List<LocalEntityData>> getEntities(EntityType type) async {
    return await _db.getEntities(type);
  }

  Future<LocalEntityData?> getEntity(EntityType type, String id) async {
    return (await _db.sqliteAsyncDB).getEntity(type, id);
  }

  Future<LocalEntityData> addOrUpdate(
    EntityType type,
    Map<String, dynamic> jsonMap, {
    String? id,
  }) => write((tx) => tx.saveEntity(type, jsonMap, id: id));

  Future<void> deleteEntry(String id) => write((tx) => tx.deleteEntity(id));

  Future<String> getHashForIds(List<String> personIds) async {
    final preHash = await _db.getPreHashForEntities(
      EntityType.cgroup,
      personIds,
    );

    if (preHash == null) {
      return "";
    }

    final hash = md5.convert(utf8.encode(preHash)).toString().substring(0, 10);
    return hash;
  }
}
