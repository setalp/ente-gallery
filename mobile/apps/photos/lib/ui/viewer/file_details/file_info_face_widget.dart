import "dart:async";
import "dart:typed_data";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show kDebugMode;
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/models/base/id.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/services/machine_learning/face_ml/face_detection/detection.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/viewer/people/cluster_page.dart";
import "package:photos/ui/viewer/people/file_face_widget.dart";
import "package:photos/ui/viewer/people/people_page.dart";
import "package:photos/ui/viewer/people/save_or_edit_person.dart";
import "package:photos/utils/dialog_util.dart";

final _logger = Logger("FileInfoFaceWidget");

class FileInfoFaceWidget extends StatefulWidget {
  final EnteFile file;
  final FaceWithoutEmbedding face;
  final Uint8List faceCrop;
  final PersonEntity? person;
  final String? clusterID;
  final double? width;
  final bool isEditMode;

  const FileInfoFaceWidget(
    this.file,
    this.face, {
    required this.faceCrop,
    this.person,
    this.clusterID,
    this.isEditMode = false,
    this.width,
    super.key,
  });

  @override
  State<FileInfoFaceWidget> createState() => _FileInfoFaceWidgetState();
}

class _FileInfoFaceWidgetState extends State<FileInfoFaceWidget> {
  bool get hasPerson => widget.person != null;
  bool get isEditMode => widget.isEditMode;
  double get thumbnailWidth => widget.width ?? 68;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            GestureDetector(
              onTap: isEditMode
                  ? (hasPerson ? _onMinusIconTap : _onPlusIconTap)
                  : _routeToPersonOrClusterPage,
              child: SizedBox.square(
                dimension: thumbnailWidth,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.button),
                  child: FileFaceWidget(
                    key: ValueKey(widget.face.faceID),
                    widget.file,
                    faceCrop: widget.faceCrop,
                  ),
                ),
              ),
            ),
            if (isEditMode) _buildEditIcon(context),
          ],
        ),
        const SizedBox(height: 8),
        ..._buildFaceInfo(),
      ],
    );
  }

  List<Widget> _buildFaceInfo() {
    final List<Widget> faceInfo = [];
    if (widget.person != null) {
      faceInfo.add(
        SizedBox(
          width: thumbnailWidth,
          child: Center(
            child: Text(
              widget.person!.data.isIgnored
                  ? '(' + context.strings.ignored + ')'
                  : widget.person!.data.name.trim(),
              style: TextStyles.body,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
        ),
      );
    }
    if (kDebugMode) {
      faceInfo.add(
        Text(
          'S:${widget.face.score.toStringAsFixed(2)}(I)',
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 1,
        ),
      );
      faceInfo.add(
        Text(
          'B:${widget.face.blur.toStringAsFixed(0)}(I)',
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 1,
        ),
      );
      faceInfo.add(
        Text(
          'D:${widget.face.detection.getFaceDirection().toDirectionString().substring(0, 3)}(I)',
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 1,
        ),
      );
      faceInfo.add(
        Text(
          'Si:${widget.face.detection.faceIsSideways().toString()}(I)',
          style: Theme.of(context).textTheme.bodySmall,
          maxLines: 1,
        ),
      );
    }
    return faceInfo;
  }

  Future<void> _routeToPersonOrClusterPage() async {
    if (widget.person != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              PeoplePage(person: widget.person!, searchResult: null),
        ),
      );
      return;
    }
    final clusterID = widget.clusterID;
    if (clusterID == null) return _onPlusIconTap();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ClusterPage(const [], clusterID: clusterID),
      ),
    );
  }

  Future<void> _onPlusIconTap() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SaveOrEditPerson(
          widget.clusterID ?? newClusterID(),
          faceID: widget.face.faceID,
          faceCrop: widget.faceCrop,
        ),
      ),
    );
  }

  Future<void> _onMinusIconTap() async {
    if (widget.person == null) return;
    final result = await showChoiceActionSheet(
      context,
      title: context.strings.removePersonLabel,
      body: context.strings.areYouSureRemoveThisFaceFromPerson,
      firstButtonLabel: context.strings.remove,
      firstButtonType: ButtonType.critical,
      secondButtonLabel: context.strings.cancel,
      isCritical: true,
    );
    if (mounted && result?.action == ButtonAction.first) {
      try {
        await PersonService.instance.removeFaceFromPerson(
          widget.face.faceID,
          widget.person!.remoteID,
        );
      } catch (e, s) {
        _logger.severe('Error removing face from person', e, s);
      }
    }
  }

  Widget _buildEditIcon(BuildContext context) {
    return Positioned(
      right: -5,
      top: -5,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => hasPerson ? _onMinusIconTap() : _onPlusIconTap(),
        child: Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: hasPerson
                ? getEnteColorScheme(context).warning500
                : getEnteColorScheme(context).primary500,
            shape: BoxShape.circle,
            border: Border.all(
              color: getEnteColorScheme(context).backgroundColour,
              width: 2,
            ),
          ),
          child: Icon(
            hasPerson ? Icons.remove : Icons.add,
            size: 12,
            color: getEnteColorScheme(context).backgroundColour,
          ),
        ),
      ),
    );
  }
}
