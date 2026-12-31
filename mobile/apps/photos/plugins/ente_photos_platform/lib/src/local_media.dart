import 'dart:io';

import 'package:flutter/services.dart';

enum LocalMediaMutationStatus { completed, cancelled }

class LocalMediaMutationResult {
  LocalMediaMutationResult({
    required this.status,
    required List<String> affectedIDs,
    required List<String> missingIDs,
  }) : affectedIDs = List.unmodifiable(affectedIDs),
       missingIDs = List.unmodifiable(missingIDs);

  const LocalMediaMutationResult._empty()
    : status = LocalMediaMutationStatus.completed,
      affectedIDs = const [],
      missingIDs = const [];

  factory LocalMediaMutationResult.fromMap(Map<dynamic, dynamic> map) {
    final status = _parseStatus(map['status']);
    final affectedIDs = _parseStringList(map['affectedIDs'], 'affectedIDs');
    final missingIDs = _parseStringList(map['missingIDs'], 'missingIDs');
    return LocalMediaMutationResult(
      status: status,
      affectedIDs: affectedIDs,
      missingIDs: missingIDs,
    );
  }

  final LocalMediaMutationStatus status;
  final List<String> affectedIDs;
  final List<String> missingIDs;

  bool get isCompleted => status == LocalMediaMutationStatus.completed;
  bool get isCancelled => status == LocalMediaMutationStatus.cancelled;
}

class LocalMediaClient {
  LocalMediaClient({MethodChannel? methodChannel, bool? isAndroidOverride})
    : _methodChannel = methodChannel ?? const MethodChannel(_methodChannelName),
      _isAndroidOverride = isAndroidOverride;

  static final instance = LocalMediaClient();
  static const _methodChannelName = 'io.ente.photos.platform/local_media';

  final MethodChannel _methodChannel;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? Platform.isAndroid;

  Future<Uint8List?> thumbnail(
    String localID, {
    required int revision,
    required String cacheKey,
    required bool video,
    required int size,
    required int quality,
  }) => _methodChannel.invokeMethod<Uint8List>('localMedia.thumbnail', {
    'localID': localID,
    'revision': revision,
    'cacheKey': cacheKey,
    'video': video,
    'size': size,
    'quality': quality,
  });

  Future<bool?> assetExists(String localID) {
    return _methodChannel.invokeMethod<bool>('localMedia.assetExists', {
      'localID': localID,
    });
  }

  /// Only accessible, non-trashed images/videos are returned. Missing access is
  /// not proof of deletion. Tokens change when MediaStore reuses a numeric ID.
  Future<Map<String, String>> assetIdentities(
    List<String> localIDs, {
    bool forSelection = false,
  }) async {
    if (localIDs.isEmpty) return {};
    if (!_isAndroid) {
      throw UnsupportedError('Local organization currently requires Android');
    }
    final result = await _methodChannel.invokeMapMethod<String, String>(
      'localMedia.assetIdentities',
      {'localIDs': localIDs, if (forSelection) 'forSelection': true},
    );
    if (result == null) {
      throw const FormatException('Media identity query returned no result');
    }
    return result;
  }

  /// Fetch both in the same MediaStore query, without reading the originals.
  Future<(Map<String, String>, Map<String, int>)> assetVersions(
    List<String> ids,
  ) async {
    final result = await _methodChannel.invokeListMethod<Map>(
      'localMedia.assetIdentities',
      {'localIDs': ids, 'revisions': true},
    );
    if (result == null || result.length != 2) {
      throw const FormatException('Missing media versions');
    }
    return (
      result.first.cast<String, String>(),
      result.last.cast<String, int>(),
    );
  }

  /// Check access without hashing unorganized media on older Android versions.
  Future<Set<String>> accessibleAssetIDs(List<String> localIDs) async {
    if (localIDs.isEmpty) return {};
    if (!_isAndroid) {
      throw UnsupportedError('Local organization requires Android');
    }
    final result = await _methodChannel.invokeMapMethod<String, String>(
      'localMedia.assetIdentities',
      {'localIDs': localIDs, 'includeIdentity': false},
    );
    if (result == null) {
      throw const FormatException('Media access query returned no result');
    }
    return result.keys.toSet();
  }

  Future<LocalMediaMutationResult> deleteAssets(List<String> localIDs) {
    return _mutate('localMedia.deleteAssets', localIDs);
  }

  Future<LocalMediaMutationResult> moveToTrash(List<String> localIDs) {
    return _mutate('localMedia.moveToTrash', localIDs);
  }

  Future<LocalMediaMutationResult> restoreFromTrash(List<String> localIDs) {
    return _mutate('localMedia.restoreFromTrash', localIDs);
  }

  Future<LocalMediaMutationResult> _mutate(
    String method,
    List<String> localIDs,
  ) async {
    if (!_isAndroid) {
      throw UnsupportedError(
        'Local media mutations are only supported on Android',
      );
    }
    if (localIDs.isEmpty) {
      return const LocalMediaMutationResult._empty();
    }
    try {
      final result = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        method,
        {'localIDs': localIDs},
      );
      if (result == null) {
        throw const FormatException('Local media mutation returned no result');
      }
      return LocalMediaMutationResult.fromMap(result);
    } on PlatformException catch (error) {
      if (error.code == 'local_media_unsupported') {
        throw UnsupportedError(
          'Local media mutations require Android 11 or newer',
        );
      }
      rethrow;
    }
  }
}

LocalMediaMutationStatus _parseStatus(Object? value) {
  if (value is! String) {
    throw const FormatException('status must be a string');
  }
  for (final candidate in LocalMediaMutationStatus.values) {
    if (candidate.name == value) {
      return candidate;
    }
  }
  throw FormatException('status has unsupported value: $value');
}

List<String> _parseStringList(Object? value, String name) {
  if (value is! List<dynamic>) {
    throw FormatException('$name must be a list');
  }
  final parsed = <String>[];
  for (final entry in value) {
    if (entry is! String) {
      throw FormatException('$name entries must be strings');
    }
    parsed.add(entry);
  }
  return parsed;
}
