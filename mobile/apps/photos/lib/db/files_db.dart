import "dart:async";
import "dart:convert";
import "dart:math";

import 'package:logging/logging.dart';
import "package:photos/core/constants.dart";
import "package:photos/db/common/base.dart";
import "package:photos/db/common/conflict_algo.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/file/local_date_time.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/location/location.dart';
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/models/metadata/file_magic.dart";
import 'package:sqlite_async/sqlite3_common.dart';
import 'package:sqlite_async/sqlite_async.dart';

class FilesDB with SqlDbBase {
  /*
  Note: columnUploadedFileID and columnCollectionID have to be compared against
  both NULL and -1 because older clients might have entries where the DEFAULT
  was unset, and a migration script to set the DEFAULT would break in case of
  duplicate entries for un-uploaded files that were created due to a collision
  in background and foreground syncs.
  */
  static const _databaseName = "ente.files.db";

  static const int _maxMaterializationPageSize = 2000;
  static const int _localDateTimeBackfillBatchSize = 500;
  static const _pubDateTime = 'pub_date_time';
  static const _localDateTimeInputs =
      "$columnGeneratedID, $columnCreationTime, "
      "CASE WHEN json_valid($columnPubMMdEncodedJson) "
      "THEN json_extract($columnPubMMdEncodedJson, '\$.$dateTimeKey') "
      "END AS $_pubDateTime";
  bool _ordersByLocalDateTime = false;

  static final Logger _logger = Logger("FilesDB");

  static const filesTable = 'files';
  static const tempTable = 'temp_files';

  static const columnGeneratedID = '_id';
  static const columnUploadedFileID = 'uploaded_file_id';
  static const columnOwnerID = 'owner_id';
  static const columnCollectionID = 'collection_id';
  static const columnLocalID = 'local_id';
  static const columnTitle = 'title';
  static const columnDeviceFolder = 'device_folder';
  static const columnLatitude = 'latitude';
  static const columnLongitude = 'longitude';
  static const columnFileType = 'file_type';
  static const columnFileSubType = 'file_sub_type';
  static const columnDuration = 'duration';
  static const columnExif = 'exif';
  static const columnHash = 'hash';
  static const columnMetadataVersion = 'metadata_version';
  static const columnIsDeleted = 'is_deleted';
  static const columnCreationTime = 'creation_time';
  static const columnModificationTime = 'modification_time';
  static const columnMediaRevision = 'updation_time';
  static const _movedFromRevision = 'moved_from_revision';
  static const columnAddedTime = 'added_time';
  static const columnEncryptedKey = 'encrypted_key';
  static const columnKeyDecryptionNonce = 'key_decryption_nonce';
  static const columnFileDecryptionHeader = 'file_decryption_header';
  static const columnThumbnailDecryptionHeader = 'thumbnail_decryption_header';
  static const columnMetadataDecryptionHeader = 'metadata_decryption_header';
  static const columnFileSize = 'file_size';

  // MMD is magic metadata.
  static const columnMMdEncodedJson = 'mmd_encoded_json';
  static const columnMMdVersion = 'mmd_ver';

  static const columnPubMMdEncodedJson = 'pub_mmd_encoded_json';
  static const columnPubMMdVersion = 'pub_mmd_ver';

  // JSON fields become columns only when needed for queries.
  static const columnMMdVisibility = 'mmd_visibility';
  static const columnLocalDateTime = 'local_datetime';

  // When columns change, also update _columnNames,
  // _generateColumnsAndPlaceholdersForInsert, and
  // _generateUpdateAssignmentsWithPlaceholders.
  static final _migrationScripts = [
    ...createTable(filesTable),
    ...alterDeviceFolderToAllowNULL(),
    ...alterTimestampColumnTypes(),
    ...addIndices(),
    ...addMetadataColumns(),
    ...addMagicMetadataColumns(),
    ...addUniqueConstraintOnCollectionFiles(),
    ...addPubMagicMetadataColumns(),
    ...createOnDeviceFilesAndPathCollection(),
    ...addFileSizeColumn(),
    ...updateIndexes(),
    ...createEntityDataTable(),
    ...addAddedTime(),
    ...addFileMaterializationOrderIndex(),
    ...addLocalDateTime(),
    ...addLocalDateTimeOrderIndex(),
    'CREATE TABLE pending_ml_edits (id INTEGER PRIMARY KEY AUTOINCREMENT, file_id INTEGER NOT NULL UNIQUE)',
    'ALTER TABLE $filesTable ADD COLUMN $_movedFromRevision INTEGER',
  ];

  static const List<String> _columnNames = [
    columnGeneratedID,
    columnLocalID,
    columnUploadedFileID,
    columnOwnerID,
    columnCollectionID,
    columnTitle,
    columnDeviceFolder,
    columnLatitude,
    columnLongitude,
    columnFileType,
    columnModificationTime,
    columnEncryptedKey,
    columnKeyDecryptionNonce,
    columnFileDecryptionHeader,
    columnThumbnailDecryptionHeader,
    columnMetadataDecryptionHeader,
    columnCreationTime,
    columnMediaRevision,
    _movedFromRevision,
    columnFileSubType,
    columnDuration,
    columnExif,
    columnHash,
    columnMetadataVersion,
    columnMMdEncodedJson,
    columnMMdVersion,
    columnMMdVisibility,
    columnPubMMdEncodedJson,
    columnPubMMdVersion,
    columnFileSize,
    columnAddedTime,
    columnLocalDateTime,
  ];

  FilesDB._privateConstructor();

  static final FilesDB instance = FilesDB._privateConstructor();

  Future<SqliteDatabase> get sqliteAsyncDB => getOrOpenDatabase(_openDatabase);

  Future<SqliteDatabase> _openDatabase() async {
    final db = await openMigratedDatabase(
      _databaseName,
      _migrationScripts,
      maxReaders: 5,
      logPath: (path) => _logger.info("DB path " + path),
    );
    final filesWithoutLocalDateTime = await db.getAll(
      'SELECT 1 FROM $filesTable WHERE $columnLocalDateTime IS NULL LIMIT 1',
    );
    _ordersByLocalDateTime = filesWithoutLocalDateTime.isEmpty;
    return db;
  }

  static List<String> createTable(String tableName) {
    return [
      '''
        CREATE TABLE $tableName (
          $columnGeneratedID INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
          $columnLocalID TEXT,
          $columnUploadedFileID INTEGER DEFAULT -1,
          $columnOwnerID INTEGER,
          $columnCollectionID INTEGER DEFAULT -1,
          $columnTitle TEXT NOT NULL,
          $columnDeviceFolder TEXT,
          $columnLatitude REAL,
          $columnLongitude REAL,
          $columnFileType INTEGER,
          $columnModificationTime TEXT NOT NULL,
          $columnEncryptedKey TEXT,
          $columnKeyDecryptionNonce TEXT,
          $columnFileDecryptionHeader TEXT,
          $columnThumbnailDecryptionHeader TEXT,
          $columnMetadataDecryptionHeader TEXT,
          $columnIsDeleted INTEGER DEFAULT 0,
          $columnCreationTime TEXT NOT NULL,
          $columnMediaRevision TEXT,
          UNIQUE($columnLocalID, $columnUploadedFileID, $columnCollectionID)
        );
      ''',
    ];
  }

  static List<String> addIndices() {
    return [
      '''
        CREATE INDEX IF NOT EXISTS collection_id_index ON $filesTable($columnCollectionID);
      ''',
      '''
        CREATE INDEX IF NOT EXISTS device_folder_index ON $filesTable($columnDeviceFolder);
      ''',
      '''
        CREATE INDEX IF NOT EXISTS creation_time_index ON $filesTable($columnCreationTime);
      ''',
      '''
        CREATE INDEX IF NOT EXISTS updation_time_index ON $filesTable($columnMediaRevision);
      ''',
    ];
  }

  static List<String> alterDeviceFolderToAllowNULL() {
    return [
      ...createTable(tempTable),
      '''
        INSERT INTO $tempTable
        SELECT *
        FROM $filesTable;

        DROP TABLE $filesTable;
        
        ALTER TABLE $tempTable 
        RENAME TO $filesTable;
    ''',
    ];
  }

  static List<String> alterTimestampColumnTypes() {
    return [
      '''
        DROP TABLE IF EXISTS $tempTable;
      ''',
      '''
        CREATE TABLE $tempTable (
          $columnGeneratedID INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
          $columnLocalID TEXT,
          $columnUploadedFileID INTEGER DEFAULT -1,
          $columnOwnerID INTEGER,
          $columnCollectionID INTEGER DEFAULT -1,
          $columnTitle TEXT NOT NULL,
          $columnDeviceFolder TEXT,
          $columnLatitude REAL,
          $columnLongitude REAL,
          $columnFileType INTEGER,
          $columnModificationTime INTEGER NOT NULL,
          $columnEncryptedKey TEXT,
          $columnKeyDecryptionNonce TEXT,
          $columnFileDecryptionHeader TEXT,
          $columnThumbnailDecryptionHeader TEXT,
          $columnMetadataDecryptionHeader TEXT,
          $columnCreationTime INTEGER NOT NULL,
          $columnMediaRevision INTEGER,
          UNIQUE($columnLocalID, $columnUploadedFileID, $columnCollectionID)
        );
      ''',
      '''
        INSERT INTO $tempTable
        SELECT 
          $columnGeneratedID,
          $columnLocalID,
          $columnUploadedFileID,
          $columnOwnerID,
          $columnCollectionID,
          $columnTitle,
          $columnDeviceFolder,
          $columnLatitude,
          $columnLongitude,
          $columnFileType,
          CAST($columnModificationTime AS INTEGER),
          $columnEncryptedKey,
          $columnKeyDecryptionNonce,
          $columnFileDecryptionHeader,
          $columnThumbnailDecryptionHeader,
          $columnMetadataDecryptionHeader,
          CAST($columnCreationTime AS INTEGER),
          CAST($columnMediaRevision AS INTEGER)
        FROM $filesTable;
      ''',
      '''
        DROP TABLE $filesTable;
      ''',
      '''
        ALTER TABLE $tempTable 
        RENAME TO $filesTable;
      ''',
    ];
  }

  static List<String> addMetadataColumns() {
    return [
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnFileSubType INTEGER;
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnDuration INTEGER;
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnExif TEXT;
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnHash TEXT;
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnMetadataVersion INTEGER;
      ''',
    ];
  }

  static List<String> addMagicMetadataColumns() {
    return [
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnMMdEncodedJson TEXT DEFAULT '{}';
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnMMdVersion INTEGER DEFAULT 0;
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnMMdVisibility INTEGER DEFAULT $visibleVisibility;
      ''',
    ];
  }

  static List<String> addUniqueConstraintOnCollectionFiles() {
    return [
      '''
      DELETE from $filesTable where $columnCollectionID || '-' || $columnUploadedFileID IN 
      (SELECT $columnCollectionID || '-' || $columnUploadedFileID from $filesTable WHERE 
      $columnCollectionID is not NULL AND $columnUploadedFileID is NOT NULL 
      AND $columnCollectionID != -1 AND $columnUploadedFileID  != -1 
      GROUP BY ($columnCollectionID || '-' || $columnUploadedFileID) HAVING count(*) > 1) 
      AND  ($columnCollectionID || '-' ||  $columnUploadedFileID || '-' || $columnGeneratedID) NOT IN 
      (SELECT $columnCollectionID || '-' ||  $columnUploadedFileID || '-' || max($columnGeneratedID) 
      from $filesTable WHERE 
      $columnCollectionID is not NULL AND $columnUploadedFileID is NOT NULL 
      AND $columnCollectionID != -1 AND $columnUploadedFileID  != -1 GROUP BY 
      ($columnCollectionID || '-' || $columnUploadedFileID) HAVING count(*) > 1);
      ''',
      '''
      CREATE UNIQUE INDEX IF NOT EXISTS cid_uid ON $filesTable ($columnCollectionID, $columnUploadedFileID)
      WHERE $columnCollectionID is not NULL AND $columnUploadedFileID is not NULL
      AND $columnCollectionID != -1 AND $columnUploadedFileID  != -1;
      ''',
    ];
  }

  static List<String> addPubMagicMetadataColumns() {
    return [
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnPubMMdEncodedJson TEXT DEFAULT '{}';
      ''',
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnPubMMdVersion INTEGER DEFAULT 0;
      ''',
    ];
  }

  static List<String> createOnDeviceFilesAndPathCollection() {
    return [
      '''
        CREATE TABLE IF NOT EXISTS device_files (
          id TEXT NOT NULL,
          path_id TEXT NOT NULL,
          UNIQUE(id, path_id)
       );
       ''',
      '''
       CREATE TABLE IF NOT EXISTS device_collections (
          id TEXT PRIMARY KEY NOT NULL,
          name TEXT,
          modified_at INTEGER NOT NULL DEFAULT 0,
          should_backup INTEGER NOT NULL DEFAULT 0,
          count INTEGER NOT NULL DEFAULT 0,
          collection_id INTEGER DEFAULT -1,
          upload_strategy INTEGER DEFAULT 0,
          cover_id TEXT
      );
      ''',
      '''
      CREATE INDEX IF NOT EXISTS df_id_idx ON device_files (id);
      ''',
      '''
      CREATE INDEX IF NOT EXISTS df_path_id_idx ON device_files (path_id);
      ''',
    ];
  }

  static List<String> createEntityDataTable() {
    return [
      '''
       CREATE TABLE IF NOT EXISTS entities (
          id TEXT PRIMARY KEY NOT NULL,
          type TEXT NOT NULL,
          ownerID INTEGER NOT NULL,
          data TEXT NOT NULL DEFAULT '{}',
          updatedAt INTEGER NOT NULL
      );
      ''',
    ];
  }

  static List<String> addFileSizeColumn() {
    return [
      '''
      ALTER TABLE $filesTable ADD COLUMN $columnFileSize INTEGER;
      ''',
    ];
  }

  static List<String> updateIndexes() {
    return [
      '''
      DROP INDEX IF EXISTS device_folder_index;
      ''',
      '''
      CREATE INDEX IF NOT EXISTS file_hash_index ON $filesTable($columnHash);
      ''',
    ];
  }

  static List<String> addAddedTime() {
    return [
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnAddedTime INTEGER NOT NULL DEFAULT -1;
      ''',
      '''
        CREATE INDEX IF NOT EXISTS added_time_index ON $filesTable($columnAddedTime);
      ''',
    ];
  }

  static List<String> addFileMaterializationOrderIndex() {
    return [
      '''
        CREATE INDEX IF NOT EXISTS file_materialization_order_index
        ON $filesTable(
          $columnCreationTime,
          $columnModificationTime,
          $columnGeneratedID
        );
      ''',
    ];
  }

  static List<String> addLocalDateTime() {
    return [
      '''
        ALTER TABLE $filesTable ADD COLUMN $columnLocalDateTime INTEGER;
      ''',
    ];
  }

  static List<String> addLocalDateTimeOrderIndex() {
    return [
      '''
        CREATE INDEX IF NOT EXISTS local_datetime_order_index
        ON $filesTable(
          $columnLocalDateTime,
          $columnModificationTime,
          $columnGeneratedID
        );
      ''',
    ];
  }

  Future<void> clearTable() async {
    final db = await instance.sqliteAsyncDB;
    await db.execute('DELETE FROM $filesTable');
    _ordersByLocalDateTime = true;
    await db.execute('DELETE FROM device_files');
    await db.execute('DELETE FROM device_collections');
    await db.execute('DELETE FROM entities');
    await db.execute('DELETE FROM pending_ml_edits');
  }

  Future<void> insertMultiple(
    List<EnteFile> files, {
    SqliteAsyncConflictAlgorithm conflictAlgorithm =
        SqliteAsyncConflictAlgorithm.replace,
  }) async {
    if (files.isEmpty) return;

    final startTime = DateTime.now();
    final db = await sqliteAsyncDB;

    final withIdParams = <List<Object?>>[];
    const withIdColumnNames = _columnNames;
    final withoutIdParams = <List<Object?>>[];
    final withoutIdColumns = _columnNames
        .where((column) => column != columnGeneratedID)
        .toList();

    for (final file in files) {
      if (file.generatedID == null) {
        withoutIdParams.add(_getParameterSetForFile(file));

        if (withoutIdParams.length == 400) {
          await _insertBatch(
            conflictAlgorithm,
            withoutIdColumns,
            db,
            withoutIdParams,
          );
          withoutIdParams.clear();
        }
      } else {
        withIdParams.add(_getParameterSetForFile(file));
        if (withIdParams.length == 400) {
          await _insertBatch(
            conflictAlgorithm,
            withIdColumnNames,
            db,
            withIdParams,
          );
          withIdParams.clear();
        }
      }
    }

    if (withIdParams.isNotEmpty) {
      await _insertBatch(
        conflictAlgorithm,
        withIdColumnNames,
        db,
        withIdParams,
      );
    }

    if (withoutIdParams.isNotEmpty) {
      await _insertBatch(
        conflictAlgorithm,
        withoutIdColumns,
        db,
        withoutIdParams,
      );
    }
    final duration = DateTime.now().difference(startTime);
    _logger.info(
      "Batch insert of ${files.length} took ${duration.inMilliseconds}ms.",
    );
  }

  Future<int> insertAndGetId(EnteFile file) async {
    _logger.info("Inserting $file");
    final db = await instance.sqliteAsyncDB;
    final columnsAndPlaceholders = _generateColumnsAndPlaceholdersForInsert(
      fileGenId: file.generatedID,
    );
    final values = _getParameterSetForFile(file);
    return await db.writeTransaction((tx) async {
      await tx.execute(
        'INSERT OR REPLACE INTO $filesTable (${columnsAndPlaceholders["columns"]}) VALUES (${columnsAndPlaceholders["placeholders"]})',
        values,
      );
      final result = await tx.get('SELECT last_insert_rowid()');
      return result["last_insert_rowid()"] as int;
    });
  }

  Future<EnteFile?> getFile(int generatedID) async {
    final db = await instance.sqliteAsyncDB;
    final results = await db.getAll(
      'SELECT * FROM $filesTable WHERE $columnGeneratedID = ?',
      [generatedID],
    );
    if (results.isEmpty) {
      return null;
    }
    return convertToFiles(results)[0];
  }

  Future<FileLoadResult> getHomeFiles(
    int startTime,
    int endTime, {
    int? limit,
    bool? asc,
    bool forDateJump = false,
  }) async {
    final order = await _galleryOrder(asc, startTime, endTime);
    final time = order.creationTimeRangeColumn;
    // Date jumps use the search library, including one row per local ID
    // even when the target isn't visible on Home.
    final where = <String>[
      '$time >= ? AND $time <= ?',
      if (!forDateJump)
        '($columnMMdVisibility IS NULL OR $columnMMdVisibility = ?)',
      '$columnLocalID IS NOT NULL',
    ];

    return _loadMaterializedFiles(
      whereClause: where.join(' AND '),
      whereArguments: [startTime, endTime, if (!forDateJump) visibleVisibility],
      order: order,
      limit: limit,
      dedupeByLocalID: forDateJump,
    );
  }

  static List<EnteFile> deduplicateByLocalID(List<EnteFile> files) {
    final localIDs = <String>{};
    final List<EnteFile> deduplicatedFiles = [];
    for (final file in files) {
      final id = file.localID;
      if (id != null && localIDs.add(id)) deduplicatedFiles.add(file);
    }
    return deduplicatedFiles;
  }

  Future<List<EnteFile>> getPendingLocalFiles(
    int processingVersion, {
    required int limit,
    ({int creationTime, int generatedID})? cursor,
  }) async {
    final db = await instance.sqliteAsyncDB;
    // Page through the creation-time index. Only check for legacy duplicate
    // rows of this local ID, rather than grouping the library for every page.
    const pending =
        '''
      ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
      AND ($columnMetadataVersion IS NULL OR $columnMetadataVersion < ?1)
    ''';
    final results = await db.getAll(
      '''
      SELECT * FROM $filesTable AS f
      WHERE $columnLocalID IS NOT NULL AND $columnLocalID != -1 AND $pending
        AND NOT EXISTS (
          SELECT 1 FROM $filesTable
          WHERE $columnLocalID = f.$columnLocalID
            AND $columnGeneratedID > f.$columnGeneratedID AND $pending
        )
        ${cursor == null ? '' : 'AND ($columnCreationTime, $columnGeneratedID) < (?, ?)'}
      ORDER BY $columnCreationTime DESC, $columnGeneratedID DESC LIMIT ?
    ''',
      [
        processingVersion,
        if (cursor != null) ...[cursor.creationTime, cursor.generatedID],
        limit,
      ],
    );
    return convertToFiles(results);
  }

  Future<Map<String, int?>> getLocalFileRevisions() async {
    final db = await instance.sqliteAsyncDB;
    final rows = await db.getAll(
      'SELECT $columnLocalID, $columnMediaRevision FROM $filesTable '
      'WHERE $columnLocalID IS NOT NULL AND ($columnOwnerID IS NULL OR $columnOwnerID = -1)',
    );
    return {
      for (final row in rows)
        row[columnLocalID] as String: row[columnMediaRevision] as int?,
    };
  }

  // Only advance the exact generation moved by Gallery. An earlier edit or
  // a later write will still have a different revision on the next scan.
  Future<void> recordMovedRevisions(Map<String, (int, int)> moves) async {
    if (moves.isEmpty) return;
    await (await sqliteAsyncDB).executeBatch(
      'UPDATE $filesTable SET $_movedFromRevision = COALESCE($_movedFromRevision, $columnMediaRevision), '
      '$columnMediaRevision = ? '
      'WHERE $columnLocalID = ? AND $columnMediaRevision = ? '
      'AND ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)',
      [
        for (final e in moves.entries) [e.value.$2, e.key, e.value.$1],
      ],
    );
  }

  Future<void> refreshModifiedLocalFiles(
    List<EnteFile> files,
    Map<String, int> mlIDs,
  ) async {
    final db = await instance.sqliteAsyncDB;
    await db.writeTransaction((tx) async {
      final modified = <int>[];
      for (final file in files) {
        final rows = await tx.execute(
          '''
          UPDATE $filesTable
          SET $columnModificationTime = ?,
              $_movedFromRevision = NULL,
              $columnFileSize = NULL,
              $columnMediaRevision = COALESCE(?, $columnMediaRevision),
              $columnDuration = COALESCE(?, $columnDuration),
              $columnCreationTime = COALESCE(?, $columnCreationTime),
              $columnLatitude = NULL,
              $columnLongitude = NULL,
              $columnPubMMdEncodedJson = json_patch(COALESCE($columnPubMMdEncodedJson, '{}'), ?),
              $columnMetadataVersion = -1
          WHERE $columnLocalID = ? AND ($columnModificationTime != ? OR $columnMediaRevision != ?)
            AND ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
          RETURNING $_localDateTimeInputs
          ''',
          [
            file.modificationTime,
            file.mediaRevision,
            file.duration,
            file.creationTime,
            jsonEncode({
              widthKey: file.hasDimensions ? file.width : null,
              heightKey: file.hasDimensions ? file.height : null,
              dateTimeKey: null,
              mediaTypeKey: null,
              motionVideoIndexKey: null,
            }),
            file.localID,
            file.modificationTime,
            file.mediaRevision,
          ],
        );
        if (rows.isNotEmpty) {
          await _writeLocalDateTimes(tx, rows);
          if (mlIDs[file.localID] case final id?) modified.add(id);
        }
      }
      await queueMlEdits(modified, tx: tx);
      await tx.executeBatch(
        '''
        UPDATE $filesTable SET $columnTitle = ?1, $columnDeviceFolder = ?2, $columnMediaRevision = COALESCE(?4, $columnMediaRevision)
        WHERE $columnLocalID = ?3 AND ($columnTitle IS NOT ?1 OR $columnDeviceFolder IS NOT ?2 OR ($columnMediaRevision IS NULL AND ?4 IS NOT NULL))
          AND ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
      ''',
        [
          for (final file in files)
            if (file.title != null && file.deviceFolder != null)
              [file.title, file.deviceFolder, file.localID, file.mediaRevision],
        ],
      );
    });
  }

  // Keep edits until the separate ML store has invalidated the old pixels.
  // Stable ML IDs survive a move without retargeting a reused MediaStore ID.
  Future<void> queueMlEdits(Iterable<int> ids, {SqliteWriteContext? tx}) async {
    if (ids.isEmpty) return;
    await (tx ?? await sqliteAsyncDB).executeBatch(
      'INSERT OR REPLACE INTO pending_ml_edits (file_id) VALUES (?)',
      [
        for (final id in ids) [id],
      ],
    );
  }

  Future<Set<int>> pendingEditIds([
    Iterable<int>? candidates,
    SqliteWriteContext? tx,
  ]) async {
    if (candidates != null &&
        (candidates.isEmpty || (tx == null && !await hasPendingEdits()))) {
      return {};
    }
    final db = tx ?? await sqliteAsyncDB;
    const query = 'SELECT file_id FROM pending_ml_edits';
    final rows = candidates == null
        ? await db.getAll(query)
        : await db.getAll(
            '$query WHERE file_id IN (SELECT value FROM json_each(?))',
            [jsonEncode(candidates.toList())],
          );
    return {for (final row in rows) row['file_id'] as int};
  }

  Future<bool> hasPendingEdits() async {
    final db = await sqliteAsyncDB;
    return (await db.getAll(
      'SELECT 1 FROM pending_ml_edits LIMIT 1',
    )).isNotEmpty;
  }

  Future<Map<int, int>> invalidatePendingEdits(
    Future<void> Function(List<int>) invalidate, {
    bool Function(int)? retainUntilIndexed,
  }) async {
    final db = await sqliteAsyncDB;
    final rows = await db.getAll('SELECT * FROM pending_ml_edits ORDER BY id');
    if (rows.isEmpty) return {};
    final edits = {
      for (final row in rows) row['file_id'] as int: row['id'] as int,
    };
    await invalidate(edits.keys.toList());
    // Keep old face assignments for matching, but hide them until replacement.
    final completed = <int>[];
    edits.removeWhere((fileID, id) {
      if (retainUntilIndexed?.call(fileID) ?? false) return false;
      completed.add(id);
      return true;
    });
    await completeMlEdits(completed);
    return edits;
  }

  Future<void> completeMlEdits(List<int> ids) async {
    if (ids.isEmpty) return;
    // A repeated edit gets a new queue ID and must survive a late completion.
    await (await sqliteAsyncDB).execute(
      'DELETE FROM pending_ml_edits WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids)],
    );
  }

  Future<bool> updateOfflineImportMetadata(
    int generatedID, {
    required int processingVersion,
    required int modificationTime,
    int? mediaRevision,
    int? creationTime,
    String? dateTime,
    Location? location,
    int? fileSize,
    ({int width, int height})? dimensions,
    int? mediaType,
    int? motionVideoIndex,
  }) async {
    final db = await instance.sqliteAsyncDB;
    return db.writeTransaction((tx) async {
      final rows = await tx.execute(
        '''
        UPDATE $filesTable
        SET  $columnCreationTime = COALESCE(?, $columnCreationTime),
              $columnLatitude = COALESCE(?, $columnLatitude),
              $columnLongitude = COALESCE(?, $columnLongitude),
              $columnFileSize = COALESCE(?, $columnFileSize),
              $columnPubMMdEncodedJson = json_patch(COALESCE($columnPubMMdEncodedJson, '{}'), ?),
              $columnMetadataVersion = ?
        WHERE $columnGeneratedID = ? AND $columnModificationTime = ? AND $columnMediaRevision IS ?
          AND ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
        RETURNING $_localDateTimeInputs;
      ''',
        [
          creationTime,
          location?.latitude,
          location?.longitude,
          fileSize,
          jsonEncode({
            if (dimensions != null) ...{
              widthKey: dimensions.width,
              heightKey: dimensions.height,
            },
            dateTimeKey: ?dateTime,
            mediaTypeKey: ?mediaType,
            if (mediaType != null || motionVideoIndex != null)
              motionVideoIndexKey: motionVideoIndex,
          }),
          processingVersion,
          generatedID,
          modificationTime,
          mediaRevision,
        ],
      );
      await _writeLocalDateTimes(tx, rows);
      return rows.isNotEmpty;
    });
  }

  Future<void> backfillLocalDateTimes() async {
    final db = await instance.sqliteAsyncDB;
    int? lastGeneratedID;
    while (true) {
      final afterGeneratedID = lastGeneratedID;
      final rows = await db.writeTransaction((tx) async {
        final rows = await tx.getAll(
          'SELECT $_localDateTimeInputs FROM $filesTable NOT INDEXED '
          'WHERE $columnLocalDateTime IS NULL '
          '${afterGeneratedID == null ? '' : 'AND $columnGeneratedID > ? '}'
          'ORDER BY $columnGeneratedID LIMIT ?',
          [?afterGeneratedID, _localDateTimeBackfillBatchSize],
        );
        await _writeLocalDateTimes(tx, rows);
        return rows;
      });
      if (rows.length < _localDateTimeBackfillBatchSize) {
        _ordersByLocalDateTime = true;
        return;
      }
      lastGeneratedID = rows.last[columnGeneratedID] as int;
    }
  }

  Future<void> _writeLocalDateTimes(
    SqliteWriteContext tx,
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return;
    await tx.executeBatch(
      'UPDATE $filesTable SET $columnLocalDateTime = ? '
      'WHERE $columnGeneratedID = ?',
      [
        for (final row in rows)
          [_localDateTimeForRow(row), row[columnGeneratedID]],
      ],
    );
  }

  int _localDateTimeForRow(Map<String, dynamic> row) {
    final dateTime = row[_pubDateTime];
    return localDateTimeOf(
      row[columnCreationTime] as int,
      dateTime is String ? dateTime : null,
    );
  }

  Future<bool> ordersByLocalDateTime() async {
    await sqliteAsyncDB;
    return _ordersByLocalDateTime;
  }

  Future<bool> ordersRangeByLocalDateTime(int startTime, int endTime) async =>
      startTime <= galleryLoadStartTime &&
      endTime >= galleryLoadEndTime &&
      await ordersByLocalDateTime();

  Future<_MaterializedFileOrder> _galleryOrder(
    bool? asc,
    int startTime,
    int endTime,
  ) async {
    final ascending = asc ?? false;
    if (await ordersRangeByLocalDateTime(startTime, endTime)) {
      return ascending
          ? _MaterializedFileOrder.localDateTimeThenModificationThenIdAscending
          : _MaterializedFileOrder
                .localDateTimeThenModificationThenIdDescending;
    }
    return ascending
        ? _MaterializedFileOrder.creationThenModificationThenIdAscending
        : _MaterializedFileOrder.creationThenModificationThenIdDescending;
  }

  Future<void> update(EnteFile file) async {
    final db = await instance.sqliteAsyncDB;
    final parameterSet = _getParameterSetForFile(file)..add(file.generatedID);
    final updateAssignments = _generateUpdateAssignmentsWithPlaceholders(
      fileGenId: file.generatedID,
    );
    await db.execute(
      'UPDATE $filesTable '
      'SET $updateAssignments WHERE $columnGeneratedID = ?',
      parameterSet,
    );
  }

  Future<bool> deleteLocalFile(EnteFile file) async {
    final db = await instance.sqliteAsyncDB;
    // The absence check may have raced a move, edit or reimport.
    final removed = await db.execute(
      '''
      DELETE FROM $filesTable
      WHERE $columnGeneratedID = ? AND $columnLocalID = ?
        AND $columnModificationTime IS ? AND $columnMediaRevision IS ?
        AND ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
      RETURNING $columnGeneratedID
      ''',
      [
        file.generatedID,
        file.localID,
        file.modificationTime,
        file.mediaRevision,
      ],
    );
    return removed.isNotEmpty;
  }

  Future<List<EnteFile>> getLocalFiles(
    List<String> localIDs, {
    bool dedupeByLocalID = false,
    int? creationStartTime,
    int? creationEndTime,
    int? limit,
    bool? asc,
  }) async {
    if (localIDs.isEmpty) return [];
    // One bound JSON array avoids both quoting IDs and SQLite's parameter limit.
    final parameters = <Object?>[jsonEncode(localIDs)];
    var where = '$columnLocalID IN (SELECT value FROM json_each(?))';
    if (creationStartTime != null) {
      where += ' AND $columnCreationTime >= ?';
      parameters.add(creationStartTime);
    }
    if (creationEndTime != null) {
      where += ' AND $columnCreationTime <= ?';
      parameters.add(creationEndTime);
    }
    if (dedupeByLocalID) {
      where =
          '$columnGeneratedID IN (SELECT MAX($columnGeneratedID) FROM $filesTable '
          'WHERE $where GROUP BY $columnLocalID)';
    }
    final query = _buildMaterializedFileQuery(
      columns: '*',
      whereClause: where,
      order: await _galleryOrder(
        asc,
        creationStartTime ?? galleryLoadStartTime,
        creationEndTime ?? galleryLoadEndTime,
      ),
      hasPageBoundary: false,
    );
    parameters.add(limit ?? -1);
    final db = await sqliteAsyncDB;
    final withLocalDateTime = _ordersByLocalDateTime;
    // A single cursor avoids repeating ID grouping and sorting for each page.
    return db.readTransaction(
      (tx) => tx.computeWithDatabase((database) async {
        final statement = database.prepare(query);
        try {
          final rows = statement.selectCursor(parameters);
          final files = <EnteFile>[];
          while (rows.moveNext()) {
            files.add(
              _getFileFromRow(
                rows.current,
                withLocalDateTime: withLocalDateTime,
              ),
            );
          }
          return files;
        } finally {
          statement.dispose();
        }
      }),
    );
  }

  Future<List<EnteFile>> deleteUnSyncedLocalFiles(List<String> localIDs) async {
    if (localIDs.isEmpty) return [];
    final db = await instance.sqliteAsyncDB;
    final deleted = await db.execute(
      '''
      DELETE FROM $filesTable
      WHERE ($columnUploadedFileID IS NULL OR $columnUploadedFileID = -1)
        AND $columnLocalID IN (SELECT value FROM json_each(?))
      RETURNING *
    ''',
      [jsonEncode(localIDs)],
    );
    return convertToFiles(deleted);
  }

  List<EnteFile> convertToFiles(List<Map<String, dynamic>> results) {
    final List<EnteFile> files = [];
    for (final result in results) {
      files.add(
        _getFileFromRow(result, withLocalDateTime: _ordersByLocalDateTime),
      );
    }
    return files;
  }

  Future<List<EnteFile>> getAllFilesFromDB() async {
    final result = await _loadMaterializedFiles(
      whereClause: '$columnLocalID IS NOT NULL',
      whereArguments: const [],
      order: await _galleryOrder(
        false,
        galleryLoadStartTime,
        galleryLoadEndTime,
      ),
      dedupeByLocalID: true,
    );
    return result.files;
  }

  Future<FileLoadResult> _loadMaterializedFiles({
    required String whereClause,
    required List<Object?> whereArguments,
    required _MaterializedFileOrder order,
    bool dedupeByLocalID = false,
    int? limit,
  }) async {
    final normalizedLimit = limit != null && limit >= 0 ? limit : null;
    final database = await sqliteAsyncDB;
    final loaded = await database.readTransaction(
      (transaction) => transaction.computeWithDatabase(
        _readMaterializedFilesInDatabase(
          whereClause: whereClause,
          whereArguments: List<Object?>.of(whereArguments),
          order: order,
          withLocalDateTime: _ordersByLocalDateTime,
          limit: normalizedLimit,
          dedupeByLocalID: dedupeByLocalID,
        ),
      ),
    );
    return FileLoadResult(
      loaded.files,
      normalizedLimit != null && loaded.rawRowCount == normalizedLimit,
    );
  }

  static String _buildMaterializedFileQuery({
    required String columns,
    required String whereClause,
    required _MaterializedFileOrder order,
    required bool hasPageBoundary,
  }) {
    final pageBoundaryClause = hasPageBoundary
        ? ' AND (${order.columns.join(', ')}) ${order.comparison} '
              '(${List.filled(order.columns.length, '?').join(', ')})'
        : '';
    return 'SELECT $columns FROM $filesTable '
        'WHERE ($whereClause)$pageBoundaryClause '
        'ORDER BY ${order.orderByClause} LIMIT ?';
  }

  Future<bool> hasAnyFile({Iterable<String>? localIDs}) async {
    if (localIDs != null && localIDs.isEmpty) return false;
    final db = await instance.sqliteAsyncDB;
    final rows = localIDs == null
        ? await db.getAll('SELECT 1 FROM $filesTable LIMIT 1')
        : await db.getAll(
            'SELECT 1 FROM $filesTable '
            'WHERE $columnLocalID IN (SELECT value FROM json_each(?)) LIMIT 1',
            [jsonEncode(localIDs.toList())],
          );
    return rows.isNotEmpty;
  }

  Future<FileLoadResult> fetchLocalFilesWithLocation(
    int startTime,
    int endTime, {
    int? limit,
    bool? asc,
  }) async {
    final db = await instance.sqliteAsyncDB;
    final order = await _galleryOrder(asc, startTime, endTime);
    final time = order.creationTimeRangeColumn;
    String query =
        '''
      SELECT * FROM $filesTable 
      WHERE $columnLatitude IS NOT NULL AND $columnLongitude IS NOT NULL AND
      ($columnLatitude IS NOT 0 OR $columnLongitude IS NOT 0) AND 
      $time >= ? AND $time <= ? AND
      $columnLocalID IS NOT NULL
      ORDER BY ${order.timeAndModificationOrderBy}
      ''';

    final args = [startTime, endTime];

    if (limit != null) {
      query += ' LIMIT ?';
      args.add(limit);
    }

    final results = await db.getAll(query, args);
    final files = convertToFiles(results);
    return FileLoadResult(files, files.length == limit);
  }

  String _generateUpdateAssignmentsWithPlaceholders({required int? fileGenId}) {
    final assignments = <String>[];

    for (String columnName in _columnNames) {
      if (columnName == columnGeneratedID && fileGenId == null) {
        continue;
      }
      assignments.add("$columnName = ?");
    }

    return assignments.join(",");
  }

  Map<String, String> _generateColumnsAndPlaceholdersForInsert({
    required int? fileGenId,
  }) {
    final columnNames = <String>[];

    for (String columnName in _columnNames) {
      if (columnName == columnGeneratedID && fileGenId == null) {
        continue;
      }

      columnNames.add(columnName);
    }

    return {
      "columns": columnNames.join(","),
      "placeholders": List.filled(columnNames.length, "?").join(","),
    };
  }

  List<Object?> _getParameterSetForFile(EnteFile file) {
    final values = <Object?>[];

    double? latitude = file.location?.latitude;
    double? longitude = file.location?.longitude;

    int? creationTime = file.creationTime;
    if (file.pubMagicMetadata != null) {
      if (file.pubMagicMetadata!.editedTime != null) {
        creationTime = file.pubMagicMetadata!.editedTime;
      }
      if (file.pubMagicMetadata!.lat != null &&
          file.pubMagicMetadata!.long != null) {
        latitude = file.pubMagicMetadata!.lat;
        longitude = file.pubMagicMetadata!.long;
      }
    }

    if (file.generatedID != null) {
      values.add(file.generatedID);
    }
    values.addAll([
      file.localID,
      file.uploadedFileID ?? -1,
      file.ownerID,
      file.collectionID ?? -1,
      file.title,
      file.deviceFolder,
      latitude,
      longitude,
      getInt(file.fileType),
      file.modificationTime,
      file.encryptedKey,
      file.keyDecryptionNonce,
      file.fileDecryptionHeader,
      file.thumbnailDecryptionHeader,
      file.metadataDecryptionHeader,
      creationTime,
      file.mediaRevision,
      file.movedFromRevision,
      file.fileSubType ?? -1,
      file.duration ?? 0,
      file.exif,
      file.hash,
      file.metadataVersion,
      file.mMdEncodedJson ?? '{}',
      file.mMdVersion,
      file.magicMetadata.visibility,
      file.pubMmdEncodedJson ?? '{}',
      file.pubMmdVersion,
      file.fileSize,
      file.addedTime ?? -1,
      creationTime == null
          ? null
          : localDateTimeOf(creationTime, file.pubMagicMetadata?.dateTime),
    ]);

    return values;
  }

  Future<void> _insertBatch(
    SqliteAsyncConflictAlgorithm conflictAlgorithm,
    Iterable<String> columnNames,
    SqliteDatabase db,
    List<List<Object?>> parameterSets,
  ) async {
    final valuesPlaceholders = List.filled(columnNames.length, "?").join(",");
    final columnNamesJoined = columnNames.join(",");
    await db.executeBatch('''
          INSERT OR ${conflictAlgorithm.name.toUpperCase()} INTO $filesTable($columnNamesJoined) VALUES($valuesPlaceholders)
                                  ''', parameterSets);
  }

  static EnteFile _getFileFromRow(
    Map<String, dynamic> row, {
    bool withLocalDateTime = false,
  }) {
    final file = EnteFile();
    file.generatedID = row[columnGeneratedID];
    file.localID = row[columnLocalID];
    file.uploadedFileID = row[columnUploadedFileID] == -1
        ? null
        : row[columnUploadedFileID];
    file.ownerID = row[columnOwnerID];
    file.collectionID = row[columnCollectionID] == -1
        ? null
        : row[columnCollectionID];
    file.title = row[columnTitle];
    file.deviceFolder = row[columnDeviceFolder];
    if (row[columnLatitude] != null && row[columnLongitude] != null) {
      file.location = Location(
        latitude: row[columnLatitude],
        longitude: row[columnLongitude],
      );
    }
    file.fileType = getFileType(row[columnFileType]);
    file.creationTime = row[columnCreationTime];
    file.modificationTime = row[columnModificationTime];
    file.mediaRevision = row[columnMediaRevision];
    file.movedFromRevision = row[_movedFromRevision];
    file.addedTime = row[columnAddedTime];
    file.encryptedKey = row[columnEncryptedKey];
    file.keyDecryptionNonce = row[columnKeyDecryptionNonce];
    file.fileDecryptionHeader = row[columnFileDecryptionHeader];
    file.thumbnailDecryptionHeader = row[columnThumbnailDecryptionHeader];
    file.metadataDecryptionHeader = row[columnMetadataDecryptionHeader];
    file.fileSubType = row[columnFileSubType] ?? -1;
    file.duration = row[columnDuration] ?? 0;
    file.exif = row[columnExif];
    file.hash = row[columnHash];
    file.metadataVersion = row[columnMetadataVersion] ?? 0;
    file.fileSize = row[columnFileSize];

    file.mMdVersion = row[columnMMdVersion] ?? 0;
    file.mMdEncodedJson = row[columnMMdEncodedJson] ?? '{}';

    file.pubMmdVersion = row[columnPubMMdVersion] ?? 0;
    file.pubMmdEncodedJson = row[columnPubMMdEncodedJson] ?? '{}';
    if (withLocalDateTime) {
      file.localDateTime = row[columnLocalDateTime];
    }
    return file;
  }
}

enum _MaterializedFileOrder {
  creationThenModificationThenIdDescending([
    FilesDB.columnCreationTime,
    FilesDB.columnModificationTime,
    FilesDB.columnGeneratedID,
  ], false),
  creationThenModificationThenIdAscending([
    FilesDB.columnCreationTime,
    FilesDB.columnModificationTime,
    FilesDB.columnGeneratedID,
  ], true),
  localDateTimeThenModificationThenIdDescending([
    FilesDB.columnLocalDateTime,
    FilesDB.columnModificationTime,
    FilesDB.columnGeneratedID,
  ], false),
  localDateTimeThenModificationThenIdAscending([
    FilesDB.columnLocalDateTime,
    FilesDB.columnModificationTime,
    FilesDB.columnGeneratedID,
  ], true);

  final List<String> columns;
  final bool ascending;

  const _MaterializedFileOrder(this.columns, this.ascending);

  bool get usesLocalDateTime => columns.first == FilesDB.columnLocalDateTime;

  String get timeColumn => columns.first;

  String get timeAndModificationOrderBy =>
      '$timeColumn $direction, ${FilesDB.columnModificationTime} $direction';

  String get direction => ascending ? 'ASC' : 'DESC';

  String get creationTimeRangeColumn => usesLocalDateTime
      ? '+${FilesDB.columnCreationTime}'
      : FilesDB.columnCreationTime;

  String get comparison => ascending ? '>' : '<';

  String get orderByClause => columns
      .map((column) => '$column ${ascending ? 'ASC' : 'DESC'}')
      .join(', ');

  _FilePageBoundary boundaryFrom(Map<String, dynamic> row) => _FilePageBoundary(
    columns.map<Object?>((column) => row[column]).toList(growable: false),
  );
}

class _FilePageBoundary {
  final List<Object?> values;

  const _FilePageBoundary(this.values);
}

Future<({List<EnteFile> files, int rawRowCount})> Function(CommonDatabase)
_readMaterializedFilesInDatabase({
  required String whereClause,
  required List<Object?> whereArguments,
  required _MaterializedFileOrder order,
  required bool withLocalDateTime,
  int? limit,
  required bool dedupeByLocalID,
}) {
  return (CommonDatabase database) async {
    final files = <EnteFile>[];
    var rawRowCount = 0;
    _FilePageBoundary? pageBoundary;
    var remaining = limit;

    while (remaining == null || remaining > 0) {
      final requestedRows = remaining == null
          ? FilesDB._maxMaterializationPageSize
          : min(FilesDB._maxMaterializationPageSize, remaining);

      final rows = database.select(
        FilesDB._buildMaterializedFileQuery(
          columns: '*',
          whereClause: whereClause,
          order: order,
          hasPageBoundary: pageBoundary != null,
        ),
        <Object?>[
          ...whereArguments,
          if (pageBoundary != null) ...pageBoundary.values,
          requestedRows,
        ],
      );

      rawRowCount += rows.length;
      if (rows.length > requestedRows ||
          rows.length > FilesDB._maxMaterializationPageSize) {
        throw StateError(
          'FilesDB materialization page exceeded its configured bound',
        );
      }

      if (rows.isEmpty) {
        break;
      }

      pageBoundary = order.boundaryFrom(rows.last);
      for (final row in rows) {
        files.add(
          FilesDB._getFileFromRow(row, withLocalDateTime: withLocalDateTime),
        );
      }

      if (remaining != null) {
        remaining -= rows.length;
      }
      if (rows.length < requestedRows) {
        break;
      }
    }

    return (
      files: dedupeByLocalID ? FilesDB.deduplicateByLocalID(files) : files,
      rawRowCount: rawRowCount,
    );
  };
}
