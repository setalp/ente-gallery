import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:flutter/material.dart";
import "package:media_extension/media_extension_action_types.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/details_sheet_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/selected_files.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import 'package:photos/ui/viewer/file/file_details_widget.dart';
import "package:photos/utils/delete_file_util.dart";

Future<void> showSingleFileDeleteSheet(
  BuildContext context,
  EnteFile file, {
  Function(EnteFile)? onFileRemoved,
}) => showDeleteSheet(
  context,
  [file],
  identities: DetailsSheetPager.maybeOf(context)?.identities,
  onDeleted: (_) => onFileRemoved?.call(file),
);

Future<void> showDetailsSheet(BuildContext context, EnteFile file) async {
  if (AppLifecycleService.instance.mediaExtensionAction.action ==
      IntentAction.pick) {
    return;
  }
  final pager = DetailsSheetPager.maybeOf(context);
  final viewerFiles = List.of(pager?.files ?? const <EnteFile>[]);
  final viewerIndex = viewerFiles.indexWhere((f) => identical(f, file));
  Bus.instance.fire(
    DetailsSheetEvent(
      localID: file.localID,
      uploadedFileID: file.uploadedFileID,
      opened: true,
    ),
  );
  final identities = viewerIndex < 0
      ? SelectionIdentities.capture([file])
      : pager?.identities;
  final movedFile = await showModalBottomSheet<EnteFile>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => DetailsSheetPager(
      files: viewerIndex < 0 ? [file] : viewerFiles,
      identities: identities,
      onFileChanged: viewerIndex < 0 ? null : pager?.onFileChanged,
      child: _DraggableDetailsSheet(viewerIndex < 0 ? 0 : viewerIndex),
    ),
  );
  final closedFile = movedFile ?? file;
  Bus.instance.fire(
    DetailsSheetEvent(
      localID: closedFile.localID,
      uploadedFileID: closedFile.uploadedFileID,
      opened: false,
      moved: movedFile != null,
    ),
  );
}

class _DraggableDetailsSheet extends StatefulWidget {
  final int initialIndex;

  const _DraggableDetailsSheet(this.initialIndex);

  @override
  State<_DraggableDetailsSheet> createState() => _DraggableDetailsSheetState();
}

class _DraggableDetailsSheetState extends State<_DraggableDetailsSheet> {
  final _sheetController = DraggableScrollableController();
  late final _pageController = PageController(initialPage: widget.initialIndex);
  bool _isExpanded = false;

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetSizeChanged);
  }

  @override
  void dispose() {
    _sheetController.removeListener(_onSheetSizeChanged);
    _sheetController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onSheetSizeChanged() {
    final isNowExpanded = _sheetController.size >= 0.75;
    if (isNowExpanded != _isExpanded) {
      setState(() {
        _isExpanded = isNowExpanded;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isKeyboardOpen = MediaQuery.of(context).viewInsets.bottom > 60;
    final disableSnap = isKeyboardOpen || _isExpanded;
    final pager = DetailsSheetPager.maybeOf(context)!;
    final canSwipe = pager.files.length > 1 && !isKeyboardOpen;
    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: disableSnap ? 0.95 : 0.75,
      minChildSize: disableSnap ? 0.75 : 0.5,
      maxChildSize: 0.95,
      snap: !disableSnap,
      snapSizes: disableSnap ? null : const [0.75],
      expand: false,
      builder: (context, scrollController) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: context.componentColors.backgroundBase,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(Radii.bottomSheet),
          ),
        ),
        child: PageView.builder(
          controller: _pageController,
          physics: canSwipe ? null : const NeverScrollableScrollPhysics(),
          itemCount: pager.files.length,
          onPageChanged: (index) {
            final file = pager.files[index];
            pager.identities?.add([file]);
            pager.onFileChanged?.call(file);
          },
          itemBuilder: (context, index) => FileDetailsWidget(
            pager.files[index],
            scrollController: scrollController,
          ),
        ),
      ),
    );
  }
}
