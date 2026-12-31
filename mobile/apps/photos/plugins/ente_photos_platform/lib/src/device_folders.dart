import 'package:flutter/services.dart';

/// A physical directory on a particular storage volume.
class MediaFolder {
  const MediaFolder({
    required this.volume,
    required this.path,
    this.count = 0,
    this.modifiedAt = 0,
    this.coverID,
    this.newestPhotoTime = 0,
    this.assetDates = const [],
    this.revision,
    this.transferProblem,
  });
  factory MediaFolder.fromMap(Map<dynamic, dynamic> value) => MediaFolder(
    volume: value['volume'] as String,
    path: value['path'] as String,
    count: value['count'] as int? ?? 0,
    modifiedAt: value['modifiedAt'] as int? ?? 0,
    coverID: value['coverID'] as String?,
    revision: value['revision'] as String?,
    assetDates: (value['assetDates'] as List? ?? const [])
        .map((v) => FolderAssetDate.fromMap(v as Map))
        .toList(),
    transferProblem: value['transferProblem'] as String?,
  );
  final String volume;
  final String path;
  final int count;
  final int modifiedAt;
  final String? coverID;
  final int newestPhotoTime;
  final List<FolderAssetDate> assetDates;
  final String? revision;
  final String? transferProblem;

  MediaFolder withCover(String? id, int time) => MediaFolder(
    volume: volume,
    path: path,
    count: count,
    modifiedAt: modifiedAt,
    coverID: id,
    newestPhotoTime: time,
    revision: revision,
    transferProblem: transferProblem,
  );
  String get id => '$volume:$path';
  String get name =>
      path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? 'Storage';
  String get location =>
      volume == 'external_primary' ? path : '$volume · $path';
}

/// Lightweight MediaStore dates for files not yet in Ente's local index.
class FolderAssetDate {
  const FolderAssetDate(
    this.id,
    this.title,
    this.createdSeconds,
    this.modifiedSeconds,
  );
  factory FolderAssetDate.fromMap(Map<dynamic, dynamic> v) => FolderAssetDate(
    v['id'] as String,
    v['title'] as String,
    v['createdSeconds'] as int,
    v['modifiedSeconds'] as int,
  );
  final String id;
  final String title;
  final int createdSeconds;
  final int modifiedSeconds;
}

// Android reports the generation before and after each verified in-place move.
Map<String, (int, int)> _movedRevisions(Map<dynamic, dynamic> result) => {
  for (final entry in (result['movedRevisions'] as Map? ?? {}).entries)
    entry.key as String: (entry.value[0] as int, entry.value[1] as int),
};

class FolderTransferResult {
  const FolderTransferResult({
    required this.cancelled,
    required this.transferred,
    required this.failed,
    required this.skipped,
    this.retainedCopies = const {},
    this.movedRevisions = const {},
  });
  factory FolderTransferResult.fromMap(Map<dynamic, dynamic> value) =>
      FolderTransferResult(
        cancelled: value['cancelled'] as bool,
        transferred: Map<String, String>.from(value['transferred'] as Map),
        failed: Map<String, String>.from(value['failed'] as Map),
        skipped: List<String>.from(value['skipped'] as List),
        movedRevisions: _movedRevisions(value),
        retainedCopies: Map<String, String>.from(
          value['retainedCopies'] as Map? ?? {},
        ),
      );
  final bool cancelled;

  /// Original ID to destination ID. Same-volume moves preserve IDs; cross-volume moves and copies get new IDs.
  final Map<String, String> transferred;
  final Map<String, String> failed;
  final List<String> skipped;
  final Map<String, String> retainedCopies;
  final Map<String, (int, int)> movedRevisions;
  Set<String> get completedIDs => {...transferred.keys, ...skipped};
}

class DeviceFoldersClient {
  DeviceFoldersClient({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('io.ente.photos.platform/local_media');
  static final instance = DeviceFoldersClient();
  final MethodChannel _channel;
  Future<List<MediaFolder>> list({String? revision}) async {
    final result = await _channel.invokeListMethod<dynamic>(
      'localMedia.folders',
      {'revision': ?revision},
    );
    if (result == null) throw const FormatException('No folder query result');
    return result.map((v) => MediaFolder.fromMap(v as Map)).toList();
  }

  Future<List<MediaFolder>> destinations(
    List<String> ids, {
    String? revision,
  }) async {
    final result = await _channel.invokeListMethod<dynamic>(
      'localMedia.folderDestinations',
      {'localIDs': ids.toSet().toList(), 'revision': ?revision},
    );
    if (result == null) {
      throw const FormatException('No destination query result');
    }
    return result.map((v) => MediaFolder.fromMap(v as Map)).toList();
  }

  Future<MediaFolder> create(
    String name, {
    String volume = 'external_primary',
  }) async {
    final result = await _channel.invokeMapMethod<dynamic, dynamic>(
      'localMedia.folderCreate',
      {'name': name, 'volume': volume},
    );
    if (result == null) throw const FormatException('No folder create result');
    return MediaFolder.fromMap(result);
  }

  Future<List<DeviceStorageVolume>> volumes() async {
    final result = await _channel.invokeListMethod<dynamic>(
      'localMedia.folderVolumes',
    );
    if (result == null) throw const FormatException('No storage query result');
    return result
        .map((v) => DeviceStorageVolume(v['id'] as String, v['name'] as String))
        .toList();
  }

  Future<FolderMutationPreview> prepareMutation(
    MediaFolder folder, {
    required String action,
    String? name,
  }) async {
    final result = await _channel.invokeMapMethod<dynamic, dynamic>(
      'localMedia.folderPrepareMutation',
      {
        'volume': folder.volume,
        'path': folder.path,
        'action': action,
        'name': ?name,
      },
    );
    if (result == null) throw const FormatException('No folder preview result');
    return FolderMutationPreview.fromMap(result);
  }

  Future<FolderMutationResult> mutate(FolderMutationPreview preview) async {
    final result = await _channel.invokeMapMethod<dynamic, dynamic>(
      'localMedia.folderMutate',
      {'token': preview.token},
    );
    if (result == null) {
      throw const FormatException('No folder operation result');
    }
    return FolderMutationResult.fromMap(result);
  }

  Future<List<CompletedFolderMove>> completedMoves() async {
    final result = await _channel.invokeListMethod<dynamic>(
      'localMedia.folderCompletedMoves',
    );
    if (result == null) throw const FormatException('No move recovery result');
    return result.map((v) => CompletedFolderMove.fromMap(v as Map)).toList();
  }

  Future<void> acknowledgeMoves(List<String> keys) => _channel
      .invokeMethod<void>('localMedia.folderAcknowledgeMoves', {'keys': keys});

  Future<List<({String key, MediaFolder from, String target})>>
  completedFolderChanges() async {
    final result = await _channel.invokeListMethod<Map<dynamic, dynamic>>(
      'localMedia.folderCompletedChanges',
    );
    if (result == null) {
      throw const FormatException('No folder recovery result');
    }
    return [
      for (final entry in result)
        (
          key: entry['key'] as String,
          from: MediaFolder.fromMap(entry),
          target: entry['target'] as String,
        ),
    ];
  }

  Future<List<FolderAssetDate>> assetDates({
    MediaFolder? folder,
    List<String>? ids,
  }) async {
    if ((folder == null) == (ids == null)) {
      throw ArgumentError('Provide a folder or media IDs');
    }
    final result = await _channel.invokeListMethod<dynamic>(
      'localMedia.folderAssetDates',
      {
        if (folder != null) ...{'volume': folder.volume, 'path': folder.path},
        if (ids != null) 'localIDs': ids.toSet().toList(),
      },
    );
    if (result == null) throw const FormatException('No media dates result');
    return result.map((v) => FolderAssetDate.fromMap(v as Map)).toList();
  }

  Future<MediaFolder?> forAsset(String id) async {
    final result = await _channel.invokeMapMethod<dynamic, dynamic>(
      'localMedia.folderForAsset',
      {'localID': id},
    );
    return result == null ? null : MediaFolder.fromMap(result);
  }

  Future<FolderTransferResult> transfer(
    Map<String, String?> identities,
    MediaFolder folder, {
    required bool copy,
  }) async {
    final result = await _channel
        .invokeMapMethod<dynamic, dynamic>('localMedia.folderTransfer', {
          'localIDs': identities.keys.toList(),
          'identities': identities,
          'volume': folder.volume,
          'path': folder.path,
          'copy': copy,
        });
    if (result == null) throw const FormatException('No transfer result');
    return FolderTransferResult.fromMap(result);
  }
}

class DeviceStorageVolume {
  const DeviceStorageVolume(this.id, this.name);
  final String id;
  final String name;
}

class FolderMutationPreview {
  const FolderMutationPreview({
    required this.token,
    required this.count,
    required this.nestedFolders,
    required this.action,
    this.merge = false,
    this.destination,
  });
  factory FolderMutationPreview.fromMap(Map<dynamic, dynamic> v) =>
      FolderMutationPreview(
        token: v['token'] as String,
        count: v['count'] as int,
        nestedFolders: v['nestedFolders'] as int,
        action: v['action'] as String,
        merge: v['merge'] == true,
        destination: v['destination'] == null
            ? null
            : MediaFolder.fromMap(v['destination'] as Map),
      );
  final String token;
  final int count;
  final int nestedFolders;
  final String action;
  final bool merge;
  final MediaFolder? destination;
}

class FolderMutationResult {
  const FolderMutationResult({
    required this.cancelled,
    required this.completed,
    required this.affectedIDs,
    required this.failed,
    required this.directoryRemoved,
    required this.message,
    this.destination,
    this.movedRevisions = const {},
  });
  factory FolderMutationResult.fromMap(Map<dynamic, dynamic> v) =>
      FolderMutationResult(
        cancelled: v['cancelled'] as bool,
        completed: v['completed'] as bool,
        affectedIDs: List<String>.from(v['affectedIDs'] as List),
        movedRevisions: _movedRevisions(v),
        failed: Map<String, String>.from(v['failed'] as Map),
        directoryRemoved: v['directoryRemoved'] as bool,
        message: v['message'] as String,
        destination: v['destination'] == null
            ? null
            : MediaFolder.fromMap(v['destination'] as Map),
      );
  final bool cancelled;
  final bool completed;
  final List<String> affectedIDs;
  final Map<String, (int, int)> movedRevisions;
  final Map<String, String> failed;
  final bool directoryRemoved;
  final String message;
  final MediaFolder? destination;
}

class CompletedFolderMove {
  const CompletedFolderMove(
    this.key,
    this.sourceID,
    this.sourceIdentity,
    this.destinationID,
    this.destinationIdentity,
  );
  factory CompletedFolderMove.fromMap(Map<dynamic, dynamic> v) =>
      CompletedFolderMove(
        v['key'] as String,
        v['sourceID'] as String,
        v['sourceIdentity'] as String,
        v['destinationID'] as String,
        v['destinationIdentity'] as String,
      );
  final String key;
  final String sourceID;
  final String sourceIdentity;
  final String destinationID;
  final String destinationIdentity;
}
