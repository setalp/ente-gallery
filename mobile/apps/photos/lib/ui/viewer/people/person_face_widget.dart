import "dart:async";
import "dart:typed_data";

import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/foundation.dart" show kDebugMode;
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/events/people_changed_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/search_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/utils/face/face_thumbnail_cache.dart";

final _logger = Logger("PersonFaceWidget");

class PersonFaceWidget extends StatefulWidget {
  static String coverHeroTag({
    required String tagPrefix,
    String? personId,
    String? clusterID,
  }) => personId != null
      ? "$tagPrefix:person_cover:$personId"
      : "$tagPrefix:cluster_cover:$clusterID";

  final String? personId;
  final String? clusterID;
  final bool useFullFile;
  final VoidCallback? onErrorCallback;
  final bool keepAlive;

  // Physical pixels; null or non-positive decodes at full resolution.
  final int? cachedPixelWidth;

  const PersonFaceWidget({
    this.personId,
    this.clusterID,
    this.useFullFile = true,
    this.onErrorCallback,
    this.keepAlive = false,
    this.cachedPixelWidth,
    super.key,
  }) : assert(
         personId != null || clusterID != null,
         "PersonFaceWidget requires either personId or clusterID to be non-null",
       );

  @override
  State<PersonFaceWidget> createState() => _PersonFaceWidgetState();
}

class _PersonFaceWidgetState extends State<PersonFaceWidget>
    with AutomaticKeepAliveClientMixin {
  Future<Uint8List?>? faceCropFuture;
  int? _faceCropFileId;
  String? _faceCropFaceId;
  bool _showingFallback = false;
  bool _faceCropFailed = false;
  bool _fallbackEverUsed = false;
  int _loadGeneration = 0;
  int _faceCropRetryRevision = 0;
  StreamSubscription<PeopleChangedEvent>? _peopleChangedSubscription;

  bool get isPerson => widget.personId != null;

  @override
  bool get wantKeepAlive => widget.keepAlive;

  @override
  void initState() {
    super.initState();
    _peopleChangedSubscription = Bus.instance.on<PeopleChangedEvent>().listen((
      event,
    ) {
      if (!mounted) return;
      // New candidates can rescue a failed or pending crop without replacing
      // an existing cover.
      final retry =
          event.type == PeopleEventType.defaultType && event.person == null;
      if (retry) _faceCropRetryRevision++;
      if ((retry && _faceCropFailed) ||
          event.type == PeopleEventType.regroupedFaces ||
          (isPerson
              ? event.person?.remoteID == widget.personId
              : event.type == PeopleEventType.removedFaceFromCluster &&
                    event.source == widget.clusterID)) {
        setState(() {
          faceCropFuture = _startFaceCropLoad();
        });
      }
    });
    faceCropFuture = _startFaceCropLoad();
  }

  @override
  void didUpdateWidget(covariant PersonFaceWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.personId != widget.personId ||
        oldWidget.clusterID != widget.clusterID ||
        oldWidget.useFullFile != widget.useFullFile) {
      faceCropFuture = _startFaceCropLoad();
    }
  }

  @override
  void dispose() {
    _peopleChangedSubscription?.cancel();
    if (_faceCropFileId != null && _faceCropFaceId != null) {
      checkStopTryingToGenerateFaceThumbnails(
        _faceCropFileId!,
        faceID: _faceCropFaceId!,
        useFullFile: widget.useFullFile,
      );
      if (_fallbackEverUsed) {
        checkStopTryingToGenerateFaceThumbnails(
          _faceCropFileId!,
          faceID: _faceCropFaceId!,
          useFullFile: false,
        );
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return FutureBuilder<Uint8List?>(
      future: faceCropFuture,
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data != null) {
          // Decode by width only so portrait crops retain enough height for
          // BoxFit.cover without upscaling.
          final shouldOptimize =
              widget.cachedPixelWidth != null && widget.cachedPixelWidth! > 0;
          final ImageProvider imageProvider = shouldOptimize
              ? Image.memory(
                  snapshot.data!,
                  cacheWidth: widget.cachedPixelWidth,
                ).image
              : MemoryImage(snapshot.data!);
          return Stack(
            fit: StackFit.expand,
            children: [
              Image(image: imageProvider, fit: BoxFit.cover),
              if (kDebugMode && _showingFallback)
                Positioned(
                  top: 4,
                  right: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      "(T)",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting ||
            snapshot.connectionState == ConnectionState.active) {
          return EnteLoadingWidget(
            color: getEnteColorScheme(context).fillMuted,
          );
        }
        if (snapshot.hasError) {
          _logger.severe(
            "Error getting cover face for person",
            snapshot.error,
            snapshot.stackTrace,
          );
        } else {
          _logger.severe(
            "faceCropFuture is null, no cover face found for person or cluster.",
          );
        }
        return const _EmptyPersonThumbnail();
      },
    );
  }

  Future<Uint8List?> _startFaceCropLoad() async {
    final generation = ++_loadGeneration;
    while (true) {
      _faceCropFailed = false;
      final retryRevision = _faceCropRetryRevision;
      try {
        final crop = await _loadFaceCrop(generation);
        if (_isCurrentLoad(generation)) _faceCropFailed = crop == null;
        if (crop != null || !_hasNewFaceCropRetry(generation, retryRevision)) {
          return crop;
        }
      } catch (_) {
        if (_isCurrentLoad(generation)) _faceCropFailed = true;
        if (!_hasNewFaceCropRetry(generation, retryRevision)) rethrow;
      }
    }
  }

  bool _hasNewFaceCropRetry(int generation, int retryRevision) =>
      mounted &&
      _isCurrentLoad(generation) &&
      _faceCropRetryRevision != retryRevision;

  Future<Uint8List?> _loadFaceCrop(int generation) async {
    final String personOrClusterId = widget.personId ?? widget.clusterID!;
    if (!widget.useFullFile) {
      final Uint8List? thumbnailCrop = await _getFaceCrop(
        generation: generation,
        useFullFile: widget.useFullFile,
      );
      if (_isCurrentLoad(generation) && thumbnailCrop != null) {
        _fallbackEverUsed = true;
        _showingFallback = false;
      }
      return thumbnailCrop;
    }

    final Uint8List? fullCrop = await _getFaceCrop(
      generation: generation,
      useFullFile: widget.useFullFile,
    );
    if (fullCrop != null) {
      if (_isCurrentLoad(generation)) {
        _showingFallback = false;
      }
      return fullCrop;
    }

    _logger.warning(
      "Full face crop unavailable for $personOrClusterId, attempting thumbnail fallback.",
    );

    final Uint8List? fallbackCrop = await _getFaceCrop(
      generation: generation,
      useFullFile: false,
    );
    if (fallbackCrop != null) {
      if (_isCurrentLoad(generation)) {
        _showingFallback = true;
        _fallbackEverUsed = true;
      }
      return fallbackCrop;
    }

    _logger.warning(
      "Thumbnail fallback also unavailable for $personOrClusterId.",
    );
    return null;
  }

  Future<Uint8List?> _getFaceCrop({
    required int generation,
    required bool useFullFile,
  }) async {
    try {
      final personID = widget.personId;
      final clusterID = widget.clusterID;
      final personOrClusterId = personID ?? clusterID!;
      final mlDataDB = MLDataDB.localGalleryInstance;
      var fixedFaceID = await checkUsedFaceIDForPersonOrClusterId(
        personOrClusterId,
      );
      EnteFile? fileForFaceCrop;
      int? recentFileID;
      if (fixedFaceID != null) {
        recentFileID = getFileIdFromFaceId<int>(fixedFaceID);
        final files = await SearchService.instance.getSemanticMatches([
          recentFileID,
        ]);
        fileForFaceCrop = files[recentFileID];
        if (fileForFaceCrop == null) {
          await checkRemoveCachedFaceIDForPersonOrClusterId(personOrClusterId);
        } else {
          final cached = checkInMemoryCachedCropForPersonOrClusterID(
            personOrClusterId,
          );
          if (cached != null) return cached;
        }
      }
      // A deleted or inaccessible top match should not hide the entire group.
      for (final limit in [10, -1]) {
        if (fileForFaceCrop != null) break;
        final candidates = personID != null
            ? await mlDataDB.getFaceIDsForPersonOrderedByScore(
                personID,
                limit: limit,
              )
            : await mlDataDB.getFaceIDsForClusterOrderedByScore(
                clusterID!,
                limit: limit,
              );
        final files = await SearchService.instance.getSemanticMatches(
          candidates.map(getFileIdFromFaceId<int>),
        );
        for (final faceID in candidates) {
          final id = getFileIdFromFaceId<int>(faceID);
          final file = files[id];
          if (file == null) continue;
          fileForFaceCrop = file;
          recentFileID = id;
          fixedFaceID = faceID;
          break;
        }
        if (candidates.length < limit) break;
      }
      if (fileForFaceCrop == null || recentFileID == null) return null;

      final FaceWithoutEmbedding? face = await PersonService.instance
          .getCoverFace(
            fileID: recentFileID,
            avatarFaceID: fixedFaceID,
            personID: personID,
            clusterID: clusterID,
          );
      if (face == null) {
        _logger.severe(
          "No cover face for person: ${widget.personId} or cluster ${widget.clusterID} and fileID $recentFileID",
        );
        await checkRemoveCachedFaceIDForPersonOrClusterId(personOrClusterId);
        return null;
      }
      if (_isCurrentLoad(generation)) {
        _faceCropFileId = recentFileID;
        _faceCropFaceId = face.faceID;
      }
      final cropMap = await getCachedFaceCrops(
        fileForFaceCrop,
        [face],
        useFullFile: useFullFile,
        personOrClusterID: personOrClusterId,
        useTempCache: false,
      );
      final result = cropMap?[face.faceID];
      if (result == null) {
        _logger.severe(
          "Null cover face crop for person: ${widget.personId} or cluster ${widget.clusterID} and fileID $recentFileID",
        );
      }
      return result;
    } catch (e, s) {
      _logger.severe(
        "Error getting cover face for person: ${widget.personId} or cluster ${widget.clusterID}",
        e,
        s,
      );
      widget.onErrorCallback?.call();
      return null;
    }
  }

  bool _isCurrentLoad(int generation) => _loadGeneration == generation;
}

class _EmptyPersonThumbnail extends StatelessWidget {
  const _EmptyPersonThumbnail();

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.fillFaint,
        border: Border.all(color: colorScheme.strokeFaint, width: 1),
      ),
      child: Center(
        child: Icon(Icons.person_outline, color: colorScheme.strokeMuted),
      ),
    );
  }
}
