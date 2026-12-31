import 'dart:convert';

import 'package:photos/db/files_db.dart';
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/base/id.dart";
import "package:photos/models/local_entity_data.dart";
import 'package:sqlite_async/sqlite_async.dart';

extension EntityWrites on SqliteWriteContext {
  Future<LocalEntityData?> getEntity(EntityType type, String id) async {
    final row = await getOptional(
      'SELECT * FROM entities WHERE type = ? AND id = ?',
      [type.name, id],
    );
    return row == null ? null : LocalEntityData.fromJson(row);
  }

  Future<LocalEntityData> saveEntity(
    EntityType type,
    Map<String, dynamic> data, {
    String? id,
  }) async {
    if (type == EntityType.cgroup && data['isMe'] == true) {
      final other = await getOptional(
        "SELECT 1 FROM entities WHERE type = ? AND id IS NOT ? AND json_extract(data, '\$.isMe') = 1 LIMIT 1",
        [type.name, id],
      );
      if (other != null) {
        throw StateError("Another person is already marked as me");
      }
    }
    final entry = LocalEntityData(
      id: id ?? newID(type.name),
      type: type,
      data: jsonEncode(data),
      ownerID: -1,
      updatedAt: DateTime.now().microsecondsSinceEpoch,
    );
    if (id == null) {
      await execute(
        'INSERT INTO entities (id, type, ownerID, data, updatedAt) VALUES (?, ?, ?, ?, ?)',
        [entry.id, entry.type.name, entry.ownerID, entry.data, entry.updatedAt],
      );
    } else {
      final updated = await execute(
        'UPDATE entities SET data = ?, updatedAt = ? WHERE type = ? AND id = ? RETURNING id',
        [entry.data, entry.updatedAt, entry.type.name, entry.id],
      );
      if (updated.isEmpty) throw StateError('Entity no longer exists');
    }
    return entry;
  }

  Future<void> deleteEntity(String id) async {
    await execute('DELETE FROM entities WHERE id = ?', [id]);
  }
}

extension EntitiesDB on FilesDB {
  Future<List<LocalEntityData>> getCertainEntities(
    EntityType type,
    List<String> ids,
  ) async {
    final db = await sqliteAsyncDB;
    final List<Map<String, dynamic>> maps = await db.getAll(
      'SELECT * FROM entities WHERE type = ? AND id IN (${List.filled(ids.length, '?').join(',')})',
      [type.name, ...ids],
    );
    return List.generate(maps.length, (i) {
      return LocalEntityData.fromJson(maps[i]);
    });
  }

  Future<List<LocalEntityData>> getEntities(EntityType type) async {
    final db = await sqliteAsyncDB;
    final List<Map<String, dynamic>> maps = await db.getAll(
      'SELECT * FROM entities WHERE type = ?',
      [type.name],
    );
    return List.generate(maps.length, (i) {
      return LocalEntityData.fromJson(maps[i]);
    });
  }

  Future<String?> getPreHashForEntities(
    EntityType type,
    List<String> ids,
  ) async {
    final db = await sqliteAsyncDB;
    final maps = await db.get(
      'SELECT GROUP_CONCAT(id || \':\' || updatedAt, \',\') FROM entities WHERE type = ? AND id IN (${List.filled(ids.length, '?').join(',')})',
      [type.name, ...ids],
    );
    if (maps.isEmpty) {
      return null;
    }
    return maps.values.first as String?;
  }
}
