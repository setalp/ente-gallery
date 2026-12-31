import "dart:async";
import "dart:typed_data";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/services/machine_learning/face_ml/face_filtering/face_filtering_constants.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import "package:photos/ui/viewer/file_details/file_info_face_widget.dart";
import "package:photos/ui/viewer/people/add_files_to_person_page.dart";
import "package:photos/ui/viewer/people/people_page.dart";
import "package:photos/ui/viewer/people/person_face_widget.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/face/face_thumbnail_cache.dart";

final Logger _logger = Logger("FacesItemWidget");

class FacesItemWidget extends StatefulWidget {
  final EnteFile file;

  const FacesItemWidget(this.file, {super.key});

  @override
  State<FacesItemWidget> createState() => _FacesItemWidgetState();
}

class _FacesItemWidgetState extends State<FacesItemWidget> {
  static const double _kFaceThumbnailSize = 60;
  bool _isEditMode = false;
  bool _showRemainingFaces = false;
  bool _isLoading = true;
  bool _removed = false;
  List<_FaceInfo> _defaultFaces = [];
  List<_FaceInfo> _remainingFaces = [];
  List<PersonEntity> _manualPersons = [];
  NoFacesReason? _errorReason;
  late final StreamSubscription<PeopleChangedEvent> _peopleChangedEvent;
  late final StreamSubscription<LocalPhotosUpdatedEvent> _fileSubscription;
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    loadFaces();
    _peopleChangedEvent = Bus.instance.on<PeopleChangedEvent>().listen((_) {
      unawaited(loadFaces(isRefresh: true));
    });
    _fileSubscription = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
      event,
    ) {
      // Background sync already fires PeopleChangedEvent.
      if (event.updatedFiles.isEmpty ||
          !event.affectsContentOf(widget.file.localID)) {
        return;
      }
      if (event.isRemoval) {
        _loadVersion++;
        setState(() => _removed = true);
      } else {
        unawaited(loadFaces());
      }
    });
  }

  Future<void> loadFaces({bool isRefresh = false}) async {
    if (_removed) return;
    final version = ++_loadVersion;
    if (!isRefresh && !_isLoading) {
      setState(() {
        _isLoading = true;
        _defaultFaces = [];
        _remainingFaces = [];
      });
    }

    try {
      // A worker can remove the gallery row while its ML key is retained.
      final row = widget.file.generatedID;
      if (row != null) {
        final current = await FilesDB.instance.getFile(row);
        if (!mounted || version != _loadVersion) return;
        if (current == null || current.localID != widget.file.localID) {
          setState(() => _removed = true);
          return;
        }
      }
      final result = await _fetchFaceData();
      if (mounted && version == _loadVersion) {
        setState(() {
          _defaultFaces = result.defaultFaces;
          _remainingFaces = result.remainingFaces;
          _manualPersons = result.manualPersons;
          _errorReason = result.errorReason;
          _isLoading = false;
        });
      }
    } catch (e, s) {
      _logger.severe('Failed to load faces', e, s);
      if (mounted && version == _loadVersion) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _peopleChangedEvent.cancel();
    _fileSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_removed) return const SizedBox.shrink();
    if (_isLoading) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Center(
          child: EnteLoadingWidget(
            padding: 6,
            size: 20,
            alignment: Alignment.center,
          ),
        ),
      );
    }

    final hasFaceData = _defaultFaces.isNotEmpty || _remainingFaces.isNotEmpty;
    final hasManual = _manualPersons.isNotEmpty;
    if (!hasFaceData && !hasManual) {
      return _buildNoFacesWidget();
    }

    const double thumbnailWidth = _kFaceThumbnailSize;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(context.strings.people, style: TextStyles.h2),
            _editStateButton(),
          ],
        ),
        const SizedBox(height: Spacing.lg),
        _buildPeopleGrid(thumbnailWidth),
        if (_remainingFaces.isNotEmpty) ...[
          const SizedBox(height: Spacing.lg),
          _buildRemainingFacesSection(thumbnailWidth),
        ],
      ],
    );
  }

  Widget _buildPeopleGrid(double thumbnailWidth) {
    final children = <Widget>[];

    for (final person in _manualPersons) {
      children.add(
        _ManualPersonTag(
          key: ValueKey(person.remoteID),
          person: person,
          thumbnailWidth: thumbnailWidth,
          onTap: () => _openPersonPage(person),
          isEditMode: _isEditMode,
          onRemove: () => _onRemoveManualPerson(person),
        ),
      );
    }

    for (final faceInfo in _defaultFaces) {
      children.add(
        FileInfoFaceWidget(
          widget.file,
          faceInfo.face,
          faceCrop: faceInfo.faceCrop,
          person: faceInfo.person,
          clusterID: faceInfo.clusterID,
          width: thumbnailWidth,
          isEditMode: _isEditMode,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(right: 12.0),
      child: Wrap(runSpacing: 8, spacing: 12, children: children),
    );
  }

  Future<List<_FaceInfo>> _buildFaceInfoList(
    List<FaceWithoutEmbedding> faces,
    Map<String, String?> faceIdsToClusterIds,
    Map<String, PersonEntity> persons,
    Map<String, String> clusterIDToPerson,
    Map<String, Uint8List> faceCrops,
  ) async {
    final faceInfoList = <_FaceInfo>[];

    final faceIdToPersonID = <String, String>{};
    for (final face in faces) {
      final clusterID = faceIdsToClusterIds[face.faceID];
      if (clusterID != null) {
        final personID = clusterIDToPerson[clusterID];
        if (personID != null) {
          faceIdToPersonID[face.faceID] = personID;
        }
      }
    }

    faces.sort((a, b) {
      final aPersonID = faceIdToPersonID[a.faceID];
      final bPersonID = faceIdToPersonID[b.faceID];
      final aIsHidden = persons[aPersonID]?.data.isIgnored ?? false;
      final bIsHidden = persons[bPersonID]?.data.isIgnored ?? false;

      if (aIsHidden != bIsHidden) return aIsHidden ? 1 : -1;
      if ((aPersonID != null) != (bPersonID != null)) {
        return aPersonID != null ? -1 : 1;
      }
      return b.score.compareTo(a.score);
    });

    for (final face in faces) {
      final faceCrop = faceCrops[face.faceID];
      if (faceCrop == null) {
        _logger.severe('Missing face crop for ${face.faceID}');
        continue;
      }

      final clusterID = faceIdsToClusterIds[face.faceID];
      final person = clusterIDToPerson[clusterID] != null
          ? persons[clusterIDToPerson[clusterID]!]
          : null;

      faceInfoList.add(
        _FaceInfo(
          face: face,
          faceCrop: faceCrop,
          clusterID: clusterID,
          person: person,
        ),
      );
    }

    return faceInfoList;
  }

  List<PersonEntity> _getManualPersonsForFile(
    int fileKey,
    Map<String, PersonEntity> persons,
    List<_FaceInfo> defaultFaces,
    List<_FaceInfo> remainingFaces,
  ) {
    final existingPersonIDs = <String>{
      ...defaultFaces.map((face) => face.person?.remoteID).whereType<String>(),
      ...remainingFaces
          .map((face) => face.person?.remoteID)
          .whereType<String>(),
    };

    final manualPersons = persons.values.where((person) {
      if (existingPersonIDs.contains(person.remoteID)) {
        return false;
      }
      return person.data.manuallyAssigned.contains(fileKey);
    }).toList();

    manualPersons.sort((a, b) => compareNames(a.data.name, b.data.name));
    return manualPersons;
  }

  Widget _buildNoFacesWidget() {
    final l10n = context.strings;
    final reason = _errorReason ?? NoFacesReason.noFacesFound;
    final showManualTagOption = widget.file.localID?.isNotEmpty ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.people, style: TextStyles.h2),
        const SizedBox(height: Spacing.lg),
        if (showManualTagOption)
          MenuComponent(
            title: getNoFaceReasonText(context, reason),
            subtitle: l10n.addPerson,
            leading: const HugeIcon(
              icon: HugeIcons.strokeRoundedUserCircle,
              size: IconSizes.medium,
            ),
            trailing: Icon(
              Icons.chevron_right_rounded,
              size: IconSizes.medium,
              color: context.componentColors.textLight,
            ),
            shouldSurfaceExecutionStates: false,
            onTap: _openAddFilesToPersonPage,
          )
        else
          Text(
            getNoFaceReasonText(context, reason),
            style: TextStyles.body.copyWith(
              color: context.componentColors.textLighter,
            ),
          ),
      ],
    );
  }

  Widget _buildFaceGrid(List<_FaceInfo> faceInfoList, double thumbnailWidth) {
    return Padding(
      padding: const EdgeInsets.only(right: 12.0),
      child: Wrap(
        runSpacing: 8,
        spacing: 12,
        children: faceInfoList
            .map(
              (faceInfo) => FileInfoFaceWidget(
                widget.file,
                faceInfo.face,
                faceCrop: faceInfo.faceCrop,
                person: faceInfo.person,
                clusterID: faceInfo.clusterID,
                width: thumbnailWidth,
                isEditMode: _isEditMode,
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _buildRemainingFacesSection(double thumbnailWidth) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4.0),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleRemainingFaces,
            child: Row(
              children: [
                Text(
                  context.strings.otherDetectedFaces,
                  style: TextStyles.bodyBold,
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(right: 12.0),
                  child: Icon(
                    _showRemainingFaces
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 16,
                    color: getEnteColorScheme(context).textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_showRemainingFaces) ...[
          const SizedBox(height: 16),
          _buildFaceGrid(_remainingFaces, thumbnailWidth),
        ],
      ],
    );
  }

  Widget _editStateButton() {
    final Widget action;
    if (_isEditMode) {
      action = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButtonComponent(
            tooltip: context.strings.addPerson,
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedAdd01,
              size: IconSizes.small,
              color: context.componentColors.textLight,
            ),
            variant: IconButtonComponentVariant.secondary,
            shouldSurfaceExecutionStates: false,
            onTap: _openAddFilesToPersonPage,
          ),
          const SizedBox(width: 8),
          ButtonComponent(
            label: context.strings.done,
            variant: ButtonComponentVariant.link,
            size: ButtonComponentSize.small,
            shouldSurfaceExecutionStates: false,
            onTap: _toggleEditMode,
          ),
        ],
      );
    } else {
      action = IconButtonComponent(
        tooltip: context.strings.edit,
        icon: HugeIcon(
          icon: HugeIcons.strokeRoundedEdit03,
          size: IconSizes.small,
          color: context.componentColors.textLight,
        ),
        variant: IconButtonComponentVariant.secondary,
        shouldSurfaceExecutionStates: false,
        onTap: _toggleEditMode,
      );
    }
    return action;
  }

  void _toggleEditMode() => setState(() => _isEditMode = !_isEditMode);

  Future<_FaceDataResult> _fetchFaceData() async {
    final localId = widget.file.localID;
    if (localId == null || localId.isEmpty) {
      return _FaceDataResult(
        defaultFaces: [],
        remainingFaces: [],
        manualPersons: const [],
        errorReason: NoFacesReason.fileNotAnalyzed,
      );
    }
    final fileKey = await OfflineFilesDB.instance.getOrCreateLocalIntId(
      localId,
    );
    final persons = await PersonService.instance.getPersonsMap();
    final mlDataDB = MLDataDB.localGalleryInstance;
    final faces = await mlDataDB.getFacesForGivenFileID(fileKey);

    _FaceDataResult withoutFaces(NoFacesReason reason) {
      final manualPersons = _getManualPersonsForFile(fileKey, persons, [], []);
      return _FaceDataResult(
        defaultFaces: [],
        remainingFaces: [],
        manualPersons: manualPersons,
        errorReason: manualPersons.isEmpty ? reason : null,
      );
    }

    if (faces == null ||
        (await FilesDB.instance.pendingEditIds([fileKey])).isNotEmpty) {
      return withoutFaces(NoFacesReason.fileNotAnalyzed);
    }

    final faceIdsToClusterIds = await mlDataDB.getFaceIdsToClusterIds(
      faces.map((face) => face.faceID).toList(),
    );
    final clusterIDToPerson = await mlDataDB.getClusterIDToPersonID();
    final defaultFaces = <FaceWithoutEmbedding>[];
    final remainingFaces = <FaceWithoutEmbedding>[];

    for (final face in faces) {
      if (face.score >= kMinimumFaceShowScore) {
        defaultFaces.add(face);
      } else if (clusterIDToPerson[faceIdsToClusterIds[face.faceID] ?? ""] !=
          null) {
        defaultFaces.add(face);
      } else if (face.score >= kMinFaceDetectionScore) {
        remainingFaces.add(face);
      } else if (face.score == -1.0) {
        return withoutFaces(NoFacesReason.fileAnalysisFailed);
      }
    }
    if (defaultFaces.isEmpty && remainingFaces.isEmpty) {
      return withoutFaces(NoFacesReason.noFacesFound);
    }

    final facesToRender = [...defaultFaces, ...remainingFaces];
    final faceCrops = await getCachedFaceCrops(
      widget.file,
      facesToRender,
      useTempCache: true,
    );

    if (faceCrops == null ||
        defaultFaces.any((face) => faceCrops[face.faceID] == null)) {
      return withoutFaces(NoFacesReason.faceThumbnailGenerationFailed);
    }

    final defaultFacesInfo = await _buildFaceInfoList(
      defaultFaces,
      faceIdsToClusterIds,
      persons,
      clusterIDToPerson,
      faceCrops,
    );
    final remainingFacesInfo = await _buildFaceInfoList(
      remainingFaces,
      faceIdsToClusterIds,
      persons,
      clusterIDToPerson,
      faceCrops,
    );
    return _FaceDataResult(
      defaultFaces: defaultFacesInfo,
      remainingFaces: remainingFacesInfo,
      manualPersons: _getManualPersonsForFile(
        fileKey,
        persons,
        defaultFacesInfo,
        remainingFacesInfo,
      ),
    );
  }

  void _toggleRemainingFaces() =>
      setState(() => _showRemainingFaces = !_showRemainingFaces);

  Future<void> _openAddFilesToPersonPage() async {
    await addFilesToPerson(context, [
      widget.file,
    ], identities: DetailsSheetPager.maybeOf(context)?.identities);
  }

  Future<void> _onRemoveManualPerson(PersonEntity person) async {
    final result = await showChoiceActionSheet(
      context,
      title: context.strings.removePersonTag,
      body: context.strings.areYouSureRemoveThisPersonTag,
      firstButtonLabel: context.strings.remove,
      firstButtonType: ButtonType.critical,
      secondButtonLabel: context.strings.cancel,
      isCritical: true,
    );
    if (mounted && !_removed && result?.action == ButtonAction.first) {
      try {
        await PersonService.instance.removeManualFileAssignment(
          person.remoteID,
          widget.file.localID!,
        );
      } catch (e, s) {
        _logger.severe('Error removing manual person assignment', e, s);
      }
    }
  }

  Future<void> _openPersonPage(PersonEntity person) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => PeoplePage(person: person, searchResult: null),
      ),
    );
  }
}

class _FaceDataResult {
  final List<_FaceInfo> defaultFaces;
  final List<_FaceInfo> remainingFaces;
  final List<PersonEntity> manualPersons;
  final NoFacesReason? errorReason;

  _FaceDataResult({
    required this.defaultFaces,
    required this.remainingFaces,
    required this.manualPersons,
    this.errorReason,
  });
}

class _FaceInfo {
  final FaceWithoutEmbedding face;
  final Uint8List faceCrop;
  final String? clusterID;
  final PersonEntity? person;

  _FaceInfo({
    required this.face,
    required this.faceCrop,
    this.clusterID,
    this.person,
  });
}

class _ManualPersonTag extends StatelessWidget {
  final PersonEntity person;
  final double thumbnailWidth;
  final VoidCallback onTap;
  final bool isEditMode;
  final VoidCallback? onRemove;

  const _ManualPersonTag({
    super.key,
    required this.person,
    required this.thumbnailWidth,
    required this.onTap,
    this.isEditMode = false,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final displayName = person.data.isIgnored
        ? '(' + context.strings.ignored + ')'
        : person.data.name.trim();

    return Semantics(
      button: true,
      label: displayName,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: isEditMode ? onRemove : onTap,
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    height: thumbnailWidth,
                    width: thumbnailWidth,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.button),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(Radii.button),
                      child: PersonFaceWidget(
                        personId: person.remoteID,
                        keepAlive: true,
                      ),
                    ),
                  ),
                  if (isEditMode)
                    Positioned(
                      right: -5,
                      top: -5,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorScheme.warning500,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: colorScheme.backgroundColour,
                            width: 2,
                          ),
                        ),
                        child: Icon(
                          Icons.remove,
                          size: 12,
                          color: colorScheme.backgroundColour,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: thumbnailWidth,
                child: Center(
                  child: Text(
                    displayName,
                    style: TextStyles.body,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum NoFacesReason {
  fileNotAnalyzed,
  noFacesFound,
  faceThumbnailGenerationFailed,
  fileAnalysisFailed,
}

String getNoFaceReasonText(BuildContext context, NoFacesReason reason) {
  switch (reason) {
    case NoFacesReason.fileNotAnalyzed:
      return context.strings.imageNotAnalyzed;
    case NoFacesReason.noFacesFound:
      return context.strings.noFacesFound;
    case NoFacesReason.faceThumbnailGenerationFailed:
      return context.strings.faceThumbnailGenerationFailed;
    case NoFacesReason.fileAnalysisFailed:
      return context.strings.fileAnalysisFailed;
  }
}
