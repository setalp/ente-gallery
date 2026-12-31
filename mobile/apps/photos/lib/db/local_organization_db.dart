import 'dart:convert';

import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:photos/db/common/base.dart';
import 'package:sqlite_async/sqlite_async.dart';

/// Separate from cloud collections and the disposable media scan index. Local
/// IDs are the same MediaStore IDs used by OfflineFilesDB, qualified by a native
/// identity token so ID reuse cannot inherit the previous asset's organization.
class LocalOrganizationDB with SqlDbBase {
  LocalOrganizationDB({this.path});

  static final instance = LocalOrganizationDB();
  final String? path;
  static const _migrations = [
    '''
    CREATE TABLE local_assets (
      local_id TEXT PRIMARY KEY, identity TEXT NOT NULL,
      favorite INTEGER NOT NULL DEFAULT 0 CHECK(favorite IN (0, 1))
    );
    ''',
    // The prototype's virtual albums have been replaced by real directories.
    // Remove only app bookkeeping; favorites and device media are untouched.
    '''
    DROP TABLE IF EXISTS local_album_files;
    DROP TABLE IF EXISTS local_albums;
    ''',
    'CREATE TABLE applied_folder_moves (receipt_key TEXT PRIMARY KEY);',
    'DELETE FROM local_assets WHERE favorite = 0;',
  ];

  Future<SqliteDatabase> get database => getOrOpenDatabase(() async {
    if (path == null) {
      return openMigratedDatabase('ente.local_organization.db', _migrations);
    }
    final db = SqliteDatabase(path: path!);
    try {
      await migrate(db, _migrations);
      return db;
    } catch (_) {
      await db.close();
      rethrow;
    }
  });

  Future<void> close() async {
    await (await database).close();
    resetDatabaseFuture();
  }

  Future<Map<String, String>> read() async {
    final rows = await (await database).getAll(
      'SELECT local_id, identity FROM local_assets',
    );
    return {
      for (final row in rows)
        row['local_id'] as String: row['identity'] as String,
    };
  }

  Future<void> setFavorites(
    Map<String, String> identities,
    bool favorite,
  ) async {
    if (identities.isEmpty) return;
    final db = await database;
    await db.executeBatch(
      favorite
          ? 'INSERT OR REPLACE INTO local_assets(local_id, identity, favorite) VALUES (?, ?, 1)'
          : 'DELETE FROM local_assets WHERE local_id = ? AND identity = ?',
      [
        for (final entry in identities.entries) [entry.key, entry.value],
      ],
    );
  }

  Future<Set<String>> appliedMoves(List<CompletedFolderMove> moves) async {
    final rows = await (await database).getAll(
      'SELECT receipt_key FROM applied_folder_moves WHERE receipt_key IN (SELECT value FROM json_each(?))',
      [jsonEncode(moves.map((m) => m.key).toList())],
    );
    return rows.map((row) => row['receipt_key'] as String).toSet();
  }

  Future<void> applyCompletedMoves(List<CompletedFolderMove> moves) async {
    if (moves.isEmpty) return;
    final db = await database;
    await db.writeTransaction((tx) async {
      await tx.executeBatch(
        '''
        UPDATE OR REPLACE local_assets SET local_id = ?, identity = ?
        WHERE local_id = ? AND identity = ?
        ''',
        [
          for (final move in moves)
            [
              move.destinationID,
              move.destinationIdentity,
              move.sourceID,
              move.sourceIdentity,
            ],
        ],
      );
      await tx.executeBatch(
        'INSERT OR IGNORE INTO applied_folder_moves VALUES (?)',
        [
          for (final move in moves) [move.key],
        ],
      );
    });
  }
}
