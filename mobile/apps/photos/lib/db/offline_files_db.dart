import "dart:convert";
import "dart:io";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:photos/db/common/base.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/schema.dart";
import "package:sqlite_async/sqlite_async.dart";

class OfflineFilesDB with SqlDbBase {
  static const _databaseName = "ente.offline_files.db";
  static const _maxSqlBindParamsPerQuery = 500;

  OfflineFilesDB._privateConstructor();

  static final OfflineFilesDB instance = OfflineFilesDB._privateConstructor();

  static const _migrationScripts = [
    createOfflineFileKeyMapTable,
    'ALTER TABLE $offlineFileKeyMapTable ADD COLUMN identity TEXT;',
    'ALTER TABLE $offlineFileKeyMapTable ADD COLUMN revision INTEGER;',
  ];

  Future<SqliteDatabase> get asyncDB => getOrOpenDatabase(
    () => openMigratedDatabase(_databaseName, _migrationScripts),
  );

  /// Keep absent mappings for Trash, temporary permission loss and unmounted
  /// volumes. A reused MediaStore ID must receive a new, never-recycled ML key.
  Future<Set<String>> verifyIdentities(
    Iterable<String> localIds,
    Map<String, int> revisions,
    Map<String, int?> existing,
    Future<void> Function(Set<String>) beforeReplace,
  ) async {
    if (!Platform.isAndroid) return {};
    final replaced = <String>{};
    for (final chunk in _chunkSqlBindParams(localIds.toSet().toList())) {
      final (identities, versions) = await LocalMediaClient.instance
          .assetVersions(chunk);
      revisions.addAll(versions);
      replaced.addAll(
        await recordIdentities(
          identities,
          revisions: versions,
          existing: existing,
          beforeReplace: beforeReplace,
        ),
      );
    }
    return replaced;
  }

  Future<Set<String>> recordIdentities(
    Map<String, String> identities, {
    Map<String, int> revisions = const {},
    Map<String, int?> existing = const {},
    Future<void> Function(Set<String>)? beforeReplace,
  }) async {
    if (identities.isEmpty) return {};
    // Queue edits before advancing the key map. An interrupted scan can lose
    // the gallery row on unmount. Verified moves already match the gallery.
    final args = [
      jsonEncode({
        for (final e in identities.entries)
          e.key: [
            e.value,
            revisions[e.key],
            existing[e.key] != revisions[e.key],
          ],
      }),
    ];
    return (await asyncDB).writeTransaction((tx) async {
      final changed = await tx.getAll('''
        SELECT local_id, local_int_id, identity != (value ->> 0) AS replaced
        FROM json_each(?) JOIN $offlineFileKeyMapTable ON local_id = key
        WHERE identity != (value ->> 0)
           OR ((value ->> 2) AND (value ->> 1) IS NOT NULL
             AND (revision IS NOT (value ->> 1) OR identity LIKE 'added:%'))
        ''', args);
      final replaced = <String>{};
      final edited = <int>[];
      for (final row in changed) {
        if (row['replaced'] == 1) {
          replaced.add(row['local_id'] as String);
        } else {
          // After a remount only the key map knows the last seen generation.
          // Legacy Android only supplies size, so recheck returning files.
          edited.add(row['local_int_id'] as int);
        }
      }
      await FilesDB.instance.queueMlEdits(edited);
      // Delete stale index rows before committing this chunk. If either write
      // fails, the next scan sees a missing row or the old identity and retries.
      if (replaced.isNotEmpty) await beforeReplace?.call(replaced);
      await tx.execute('''
        INSERT OR REPLACE INTO $offlineFileKeyMapTable(local_id, local_int_id, identity, revision)
        SELECT key, CASE WHEN identity != (value ->> 0) THEN NULL ELSE local_int_id END,
               value ->> 0, COALESCE(value ->> 1, revision)
        FROM json_each(?) LEFT JOIN $offlineFileKeyMapTable ON local_id = key
        WHERE identity IS NOT (value ->> 0)
           OR ((value ->> 1) IS NOT NULL AND revision IS NOT (value ->> 1))
        ''', args);
      return replaced;
    });
  }

  /// Transfer the existing key, including both detected and manual face links.
  Future<bool> moveKeys(Iterable<CompletedFolderMove> moves) async {
    if (moves.isEmpty) return false;
    return (await asyncDB).writeTransaction((tx) async {
      final moved = await tx.execute(
        '''
        UPDATE OR REPLACE $offlineFileKeyMapTable
        SET local_id = value ->> 1, identity = value ->> 2, revision = NULL
        FROM json_each(?)
        WHERE local_id = key AND (identity IS NULL OR identity = (value ->> 0))
        RETURNING local_int_id
        ''',
        [
          jsonEncode({
            for (final m in moves)
              m.sourceID: [
                m.sourceIdentity,
                m.destinationID,
                m.destinationIdentity,
              ],
          }),
        ],
      );
      // Copy/delete receipts verify bytes at move time, not at last indexing.
      await FilesDB.instance.queueMlEdits(
        moved.map((row) => row['local_int_id'] as int),
      );
      return moved.isNotEmpty;
    });
  }

  Future<int> getOrCreateLocalIntId(String localId) async =>
      (await ensureLocalIntIds([localId]))[localId]!;

  Future<Map<int, String>> getLocalIdsForIntIds(
    Iterable<int> localIntIds,
  ) async {
    final ids = localIntIds.toSet().toList();
    if (ids.isEmpty) return {};
    final db = await asyncDB;
    final mapping = <int, String>{};
    for (final chunk in _chunkSqlBindParams(ids)) {
      final inParam = List.filled(chunk.length, '?').join(',');
      final result = await db.getAll(
        'SELECT $offlineFileKeyIntIdColumn, $offlineFileKeyLocalIdColumn FROM $offlineFileKeyMapTable WHERE $offlineFileKeyIntIdColumn IN ($inParam)',
        chunk,
      );
      for (final row in result) {
        mapping[row[offlineFileKeyIntIdColumn] as int] =
            row[offlineFileKeyLocalIdColumn] as String;
      }
    }
    return mapping;
  }

  Future<Map<String, int>> getLocalIntIdsForLocalIds(
    Iterable<String> localIds,
  ) async {
    final ids = localIds.toSet().toList();
    if (ids.isEmpty) return {};
    final db = await asyncDB;
    final mapping = <String, int>{};
    for (final chunk in _chunkSqlBindParams(ids)) {
      final inParam = List.filled(chunk.length, '?').join(',');
      final result = await db.getAll(
        'SELECT $offlineFileKeyLocalIdColumn, $offlineFileKeyIntIdColumn FROM $offlineFileKeyMapTable WHERE $offlineFileKeyLocalIdColumn IN ($inParam)',
        chunk,
      );
      for (final row in result) {
        mapping[row[offlineFileKeyLocalIdColumn] as String] =
            row[offlineFileKeyIntIdColumn] as int;
      }
    }
    return mapping;
  }

  Future<Map<String, int>> ensureLocalIntIds(Iterable<String> localIds) async {
    final ids = localIds.toSet().toList();
    if (ids.isEmpty) return {};
    final existing = await getLocalIntIdsForLocalIds(ids);
    final missing = ids.where((id) => !existing.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      final db = await asyncDB;
      final inputs = missing.map((id) => [id]).toList();
      await db.executeBatch(
        'INSERT OR IGNORE INTO $offlineFileKeyMapTable ($offlineFileKeyLocalIdColumn) VALUES (?)',
        inputs,
      );
      final inserted = await getLocalIntIdsForLocalIds(missing);
      existing.addAll(inserted);
    }
    return existing;
  }

  Iterable<List<T>> _chunkSqlBindParams<T>(List<T> values) sync* {
    for (var i = 0; i < values.length; i += _maxSqlBindParamsPerQuery) {
      final end = i + _maxSqlBindParamsPerQuery;
      yield values.sublist(i, end > values.length ? values.length : end);
    }
  }
}
