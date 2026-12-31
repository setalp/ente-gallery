import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/db/common/conflict_algo.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/local_date_time.dart';
import 'package:photos/models/file_load_result.dart';
import "package:photos/services/sync/import/model.dart";
import 'package:tuple/tuple.dart';

extension DeviceFiles on FilesDB {
  static final Logger _logger = Logger("DeviceFilesDB");

  Future<FileLoadResult> getLocalFilesPage(
    List<String> ids,
    int start,
    int end, {
    int? limit,
    bool? asc,
  }) async {
    final files = await getLocalFiles(
      ids,
      dedupeByLocalID: true,
      creationStartTime: start,
      creationEndTime: end,
      limit: limit == null ? null : limit + 1,
      asc: asc ?? false,
    );
    final hasMore = limit != null && files.length > limit;
    if (hasMore) files.removeLast();
    return FileLoadResult(files, hasMore);
  }

  /// The same indexed dates used by the gallery, keyed by current native IDs.
  /// Folder names cannot identify membership: names can repeat across volumes.
  Future<Map<String, int>> getLocalCreationTimes(List<String> localIDs) async {
    if (localIDs.isEmpty) return {};
    final db = await sqliteAsyncDB;
    final useLocalTime = await ordersByLocalDateTime();
    return db.readTransaction(
      (tx) => tx.computeWithDatabase((database) async {
        final statement = database.prepare('''
          SELECT local_id, creation_time, local_datetime FROM files
          WHERE local_id IN (SELECT value FROM json_each(?))
          GROUP BY local_id
        ''');
        try {
          final result = <String, int>{};
          final rows = statement.selectCursor([jsonEncode(localIDs)]);
          while (rows.moveNext()) {
            final row = rows.current;
            final localTime = useLocalTime
                ? row['local_datetime'] as int?
                : null;
            result[row['local_id'] as String] =
                localTime ?? phoneWallClock(row['creation_time'] as int);
          }
          return result;
        } finally {
          statement.dispose();
        }
      }),
    );
  }

  Future<void> insertPathIDToLocalIDMapping(
    Map<String, Set<String>> mappingToAdd, {
    SqliteAsyncConflictAlgorithm conflictAlgorithm =
        SqliteAsyncConflictAlgorithm.ignore,
  }) async {
    debugPrint("Inserting missing PathIDToLocalIDMapping");
    await _writeMappingInChunks(
      mappingToAdd,
      (parameterSets) => _insertBatch(parameterSets, conflictAlgorithm),
    );
  }

  Future<void> deletePathIDToLocalIDMapping(
    Map<String, Set<String>> mappingsToRemove,
  ) async {
    debugPrint("removing PathIDToLocalIDMapping");
    await _writeMappingInChunks(mappingsToRemove, _deleteBatch);
  }

  Future<void> _writeMappingInChunks(
    Map<String, Set<String>> pathIDToLocalIDs,
    Future<void> Function(List<List<Object?>> parameterSets) writeBatch,
  ) async {
    const batchSize = 10000;
    final pathIDsByLocalID = <String, List<String>>{};
    var grouped = 0;
    for (final entry in pathIDToLocalIDs.entries) {
      for (final localID in entry.value) {
        (pathIDsByLocalID[localID] ??= []).add(entry.key);
        if (++grouped % batchSize == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    }
    final localIDs = pathIDsByLocalID.length > batchSize
        ? await compute(_sortedIDs, pathIDsByLocalID.keys.toList())
        : (pathIDsByLocalID.keys.toList()..sort());
    var parameterSets = <List<Object?>>[];
    for (final localID in localIDs) {
      for (final pathID in pathIDsByLocalID[localID]!) {
        parameterSets.add([localID, pathID]);
        if (parameterSets.length == batchSize) {
          await writeBatch(parameterSets);
          parameterSets = [];
        }
      }
    }
    if (parameterSets.isNotEmpty) {
      await writeBatch(parameterSets);
    }
  }

  Future<({Map<String, Set<String>> paths, Set<String> ambiguousIDs})>
  getDevicePathMappings() async {
    try {
      final db = await sqliteAsyncDB;
      return await db.readTransaction(
        (tx) => tx.computeWithDatabase((database) async {
          final statement = database.prepare(
            'SELECT id, path_id FROM device_files ORDER BY id, path_id',
          );
          try {
            final paths = <String, Set<String>>{};
            final ambiguousIDs = <String>{};
            String? previousID;
            final rows = statement.selectCursor();
            while (rows.moveNext()) {
              final row = rows.current;
              final id = row['id'] as String;
              final pathID = row['path_id'] as String;
              (paths[pathID] ??= <String>{}).add(id);
              // An interrupted move can leave two paths for the same ID.
              if (id == previousID) ambiguousIDs.add(id);
              previousID = id;
            }
            return (paths: paths, ambiguousIDs: ambiguousIDs);
          } finally {
            statement.dispose();
          }
        }),
      );
    } catch (e) {
      _logger.severe("failed to getDevicePathMappings", e);
      rethrow;
    }
  }

  Future<Set<String>> getDevicePathIDs() async {
    final db = await sqliteAsyncDB;
    final rows = await db.getAll('''
      SELECT id FROM device_collections
      ''');
    final Set<String> result = <String>{};
    for (final row in rows) {
      result.add(row['id'] as String);
    }
    return result;
  }

  Future<void> insertLocalAssets(List<LocalPathAsset> localPathAssets) async {
    final db = await sqliteAsyncDB;
    final Map<String, Set<String>> pathIDToLocalIDsMap = {};
    try {
      final Set<String> existingPathIds = await getDevicePathIDs();
      final parameterSetsForUpdate = <List<Object?>>[];
      final parameterSetsForInsert = <List<Object?>>[];
      for (LocalPathAsset localPathAsset in localPathAssets) {
        if (localPathAsset.localIDs.isNotEmpty) {
          pathIDToLocalIDsMap[localPathAsset.pathID] = localPathAsset.localIDs;
        }
        if (existingPathIds.contains(localPathAsset.pathID)) {
          parameterSetsForUpdate.add([
            localPathAsset.pathName,
            localPathAsset.pathID,
          ]);
        } else if (localPathAsset.localIDs.isNotEmpty) {
          parameterSetsForInsert.add([
            localPathAsset.pathID,
            localPathAsset.pathName,
          ]);
        }
      }

      await db.executeBatch('''
        INSERT OR IGNORE INTO device_collections (id, name) VALUES (?, ?);
      ''', parameterSetsForInsert);

      await db.executeBatch('''
        UPDATE device_collections SET name = ? WHERE id = ?;
      ''', parameterSetsForUpdate);

      if (pathIDToLocalIDsMap.isNotEmpty) {
        await insertPathIDToLocalIDMapping(pathIDToLocalIDsMap);
      }
    } catch (e) {
      _logger.severe("failed to save path names", e);
      rethrow;
    }
  }

  Future<bool> updateDeviceCoverWithCount(
    List<Tuple2<AssetPathEntity, String>> devicePathInfo,
  ) async {
    bool hasUpdated = false;
    try {
      final db = await sqliteAsyncDB;
      final Set<String> existingPathIds = await getDevicePathIDs();
      for (Tuple2<AssetPathEntity, String> tup in devicePathInfo) {
        final AssetPathEntity pathEntity = tup.item1;
        final assetCount = await pathEntity.assetCountAsync;
        final String localID = tup.item2;
        final int modifiedAt =
            pathEntity.lastModified?.microsecondsSinceEpoch ?? 0;
        final updatedRows = await db.execute(
          '''
            INSERT INTO device_collections (id, name, count, cover_id, modified_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              name = excluded.name,
              count = excluded.count,
              cover_id = excluded.cover_id,
              modified_at = excluded.modified_at
            WHERE device_collections.name IS NOT excluded.name
              OR device_collections.count IS NOT excluded.count
              OR device_collections.cover_id IS NOT excluded.cover_id
              OR device_collections.modified_at IS NOT excluded.modified_at
            RETURNING id;
          ''',
          [pathEntity.id, pathEntity.name, assetCount, localID, modifiedAt],
        );
        if (updatedRows.isNotEmpty) {
          _logger.info(
            "Updated ${updatedRows.length} rows for ${pathEntity.name}",
          );
          hasUpdated = true;
        }
      }
      existingPathIds.removeAll(devicePathInfo.map((e) => e.item1.id).toSet());
      if (existingPathIds.isNotEmpty) {
        _logger.info('Removing missing device folders: $existingPathIds');
        // The full scan needs both sides of a move before pruning mappings.
        for (String pathID in existingPathIds) {
          final deletedRows = await db.execute(
            '''
            DELETE FROM device_collections WHERE id = ?
            RETURNING id;
          ''',
            [pathID],
          );
          hasUpdated |= deletedRows.isNotEmpty;
        }
      }
      return hasUpdated;
    } catch (e) {
      _logger.severe("failed to save path names", e);
      rethrow;
    }
  }

  Future<FileLoadResult> getFilesInDeviceCollection(
    DeviceCollection deviceCollection,
    int startTime,
    int endTime, {
    int? limit,
    bool? asc,
  }) async {
    final db = await sqliteAsyncDB;
    final order = (asc ?? false ? 'ASC' : 'DESC');
    final byLocalDateTime = await ordersRangeByLocalDateTime(
      startTime,
      endTime,
    );
    final timeColumn = byLocalDateTime
        ? FilesDB.columnLocalDateTime
        : FilesDB.columnCreationTime;
    final String rawQuery =
        '''
    SELECT *
          FROM ${FilesDB.filesTable}
          WHERE ${FilesDB.columnLocalID} IS NOT NULL AND
          ${FilesDB.columnCreationTime} >= $startTime AND
          ${FilesDB.columnCreationTime} <= $endTime AND
          ${FilesDB.columnOwnerID} IS NULL AND
          ${FilesDB.columnLocalID} IN
          (SELECT id FROM device_files WHERE path_id = ?)
          ORDER BY $timeColumn $order , ${FilesDB.columnModificationTime} $order
         ''' +
        (limit != null ? ' limit $limit;' : ';');
    final results = await db.getAll(rawQuery, [deviceCollection.id]);
    final files = convertToFiles(results);
    final dedupe = FilesDB.deduplicateByLocalID(files);
    return FileLoadResult(dedupe, files.length == limit);
  }

  Future<List<DeviceCollection>> getDeviceCollections({
    bool includeCoverThumbnail = false,
  }) async {
    debugPrint(
      "Fetching DeviceCollections From DB with thumbnail = "
      "$includeCoverThumbnail",
    );
    try {
      final db = await sqliteAsyncDB;
      final coverFiles = <EnteFile>[];
      if (includeCoverThumbnail) {
        final fileRows = await db.getAll(
          '''SELECT * FROM FILES where local_id in (select cover_id from device_collections) group by local_id;
          ''',
        );
        final files = convertToFiles(fileRows);
        coverFiles.addAll(files);
      }
      final deviceCollectionRows = await db.getAll(
        '''SELECT * from device_collections''',
      );
      final List<DeviceCollection> deviceCollections = [];
      for (var row in deviceCollectionRows) {
        final DeviceCollection deviceCollection = DeviceCollection(
          row["id"] as String,
          (row['name'] ?? '') as String,
          count: row['count'] as int,
          modifiedAt: (row["modified_at"] ?? 0) as int,
        );
        if (includeCoverThumbnail) {
          deviceCollection.thumbnail = coverFiles.firstWhereOrNull(
            (element) => element.localID == row['cover_id'],
          );
          if (deviceCollection.thumbnail == null) {
            final EnteFile? result = await getDeviceCollectionThumbnail(
              deviceCollection.id,
            );
            if (result == null) {
              _logger.info('Failed to find coverThumbnail for deviceFolder');
              continue;
            } else {
              deviceCollection.thumbnail = result;
            }
          }
        }
        deviceCollections.add(deviceCollection);
      }
      if (includeCoverThumbnail) {
        deviceCollections.sort(
          (a, b) => b.thumbnail!.galleryWallClock.compareTo(
            a.thumbnail!.galleryWallClock,
          ),
        );
      }
      return deviceCollections;
    } catch (e) {
      _logger.severe('Failed to getDeviceCollections', e);
      rethrow;
    }
  }

  Future<EnteFile?> getDeviceCollectionThumbnail(String pathID) async {
    debugPrint("Call fallback method to get potential thumbnail");
    final db = await sqliteAsyncDB;
    final time = await ordersByLocalDateTime()
        ? FilesDB.columnLocalDateTime
        : FilesDB.columnCreationTime;
    final fileRows = await db.getAll(
      '''SELECT * FROM FILES  f JOIN device_files df on f.local_id = df.id
      and df.path_id= ? order by f.$time DESC limit 1;
          ''',
      [pathID],
    );
    final files = convertToFiles(fileRows);
    if (files.isNotEmpty) {
      return files.first;
    } else {
      return null;
    }
  }

  Future<void> _insertBatch(
    List<List<Object?>> parameterSets,
    SqliteAsyncConflictAlgorithm conflictAlgorithm,
  ) async {
    final db = await sqliteAsyncDB;
    await db.executeBatch('''
        INSERT OR ${conflictAlgorithm.name.toUpperCase()}
        INTO device_files (id, path_id) VALUES (?, ?);
      ''', parameterSets);
  }

  Future<void> _deleteBatch(List<List<Object?>> parameterSets) async {
    final db = await sqliteAsyncDB;
    await db.executeBatch('''
        DELETE FROM device_files WHERE id = ? AND path_id = ?;
      ''', parameterSets);
  }
}

List<String> _sortedIDs(List<String> ids) => ids..sort();
