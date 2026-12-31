import 'dart:async';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/force_reload_trash_page_event.dart';
import 'package:photos/events/guest_view_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/ui/components/bottom_action_bar/selection_action_sheet.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/tools/collage/collage_creator_page.dart';
import 'package:photos/ui/viewer/file/detail_page.dart';
import 'package:photos/ui/viewer/people/add_files_to_person_page.dart';
import 'package:photos/utils/delete_file_util.dart';
import 'package:photos/utils/device_info.dart';
import 'package:photos/utils/dialog_util.dart';
import 'package:photos/utils/share_util.dart';

class FileSelectionActionsWidget extends StatefulWidget {
  final GalleryType type;
  final LocalOrganizationService? store;
  final SelectedFiles selectedFiles;
  final Widget selectionControls;
  final Color? backgroundColor;

  const FileSelectionActionsWidget(
    this.type,
    this.selectedFiles, {
    super.key,
    this.store,
    required this.selectionControls,
    this.backgroundColor,
  });

  @override
  State<FileSelectionActionsWidget> createState() =>
      _FileSelectionActionsWidgetState();
}

class _FileSelectionActionsWidgetState
    extends State<FileSelectionActionsWidget> {
  static final _logger = Logger('LocalFileSelectionActions');
  LocalOrganizationService get _store =>
      widget.store ?? LocalOrganizationService.instance;
  final shareButtonKey = GlobalKey();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.selectedFiles.addListener(_changed);
    _store.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.selectedFiles.removeListener(_changed);
    _store.removeListener(_changed);
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) await showGenericErrorDialog(context: context, error: error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.selectedFiles.files.toList();
    if (files.isEmpty) return const SizedBox.shrink();
    final allFavorite = files.every(_store.isFavorite);
    final strings = context.strings;
    final actions = <SelectionSheetAction>[];
    void add(
      String label,
      List<List<dynamic>>? icon,
      Future<void> Function() action, {
      Widget? iconWidget,
      bool critical = false,
      int? order,
    }) {
      actions.add(
        SelectionSheetAction(
          labelText: label,
          hugeIcon: icon,
          iconWidget: iconWidget,
          isCritical: critical,
          gridOrder: order,
          onTap: _busy ? null : () => _run(action),
        ),
      );
    }

    if (widget.type == GalleryType.trash) {
      add(strings.restore, HugeIcons.strokeRoundedRestoreBin, () async {
        await _restoreFilesFromDeviceTrash(widget.selectedFiles);
        await _store.refresh();
      });
      add(strings.permanentlyDelete, HugeIcons.strokeRoundedDelete01, () async {
        final ids = await permanentlyDeleteFromDeviceTrash(
          context,
          files.map((f) => f.localID).nonNulls.toList(),
        );
        widget.selectedFiles.unSelectAll(
          files.where((f) => ids.contains(f.localID)).toSet(),
        );
      }, critical: true);
    } else {
      add(
        allFavorite ? strings.removeFromFavorite : strings.favorite,
        allFavorite ? null : HugeIcons.strokeRoundedStar,
        () async {
          await _store.setFavorites(
            files,
            !allFavorite,
            selection: widget.selectedFiles.identities,
          );
          widget.selectedFiles.clearAll();
        },
        iconWidget: allFavorite ? const Icon(Icons.star_rounded) : null,
        order: 0,
      );
      if (supportsDeviceFolders) {
        for (final copy in [false, true]) {
          add(
            copy ? strings.galleryCopyToFolder : strings.galleryMoveToFolder,
            copy
                ? HugeIcons.strokeRoundedCopy01
                : HugeIcons.strokeRoundedImageUpload,
            () async {
              final result = await showFolderPicker(
                context,
                files,
                copy: copy,
                identities: widget.selectedFiles.identities,
              );
              if (result != null) {
                final completed = result.completedIDs;
                widget.selectedFiles.unSelectAll(
                  files.where((f) => completed.contains(f.localID)).toSet(),
                );
              }
            },
            order: copy ? 2 : 1,
          );
        }
      }
      if (hasGrantedMLConsent && files.every((file) => file.localID != null)) {
        add(strings.addPerson, HugeIcons.strokeRoundedUserCircle, () async {
          final result = await addFilesToPerson(
            context,
            files,
            identities: widget.selectedFiles.identities,
          );
          if (mounted && result != null) widget.selectedFiles.clearAll();
        });
      }
      Future<void> shareSelected({bool forceOptions = false}) => share(
        context,
        files,
        identities: widget.selectedFiles.identities,
        shareButtonKey: shareButtonKey,
        forceOptions: forceOptions,
      );
      actions.add(
        SelectionSheetAction(
          key: shareButtonKey,
          labelText: strings.share,
          hugeIcon: HugeIcons.strokeRoundedShare08,
          gridOrder: 3,
          onTap: _busy ? null : () => _run(shareSelected),
          onLongPress: _busy
              ? null
              : () => _run(() => shareSelected(forceOptions: true)),
        ),
      );
      add(
        strings.deleteFromDevice,
        HugeIcons.strokeRoundedDelete01,
        () => showDeleteSheet(
          context,
          files,
          identities: widget.selectedFiles.identities,
          onDeleted: widget.selectedFiles.unSelectAll,
        ),
        critical: true,
        order: 4,
      );
      if (CollageCreatorPage.isValidCount(files.length) &&
          files.every((f) => f.fileType != FileType.video)) {
        add(
          strings.createCollage,
          HugeIcons.strokeRoundedGridView,
          _onCreateCollageClicked,
        );
      }
      add(
        strings.guestView,
        HugeIcons.strokeRoundedIncognito,
        _onGuestViewClick,
      );
    }
    return SelectionActionSheet(
      actions: actions,
      selectionControls: widget.selectionControls,
      backgroundColor: widget.backgroundColor,
    );
  }

  Future<void> _onGuestViewClick() async {
    final selectedFiles = widget.selectedFiles.files
        .map(EnteFile.from)
        .toList();
    final identities = widget.selectedFiles.identities?.copy();
    bool stillSelected() =>
        ModalRoute.isCurrentOf(context) == true &&
        widget.selectedFiles.files.length == selectedFiles.length &&
        widget.selectedFiles.areAllSelected(selectedFiles);

    final isDeviceSupported = await LocalAuthentication().isDeviceSupported();
    if (!mounted || !stillSelected()) return;
    if (isDeviceSupported) {
      await identities?.verify(selectedFiles);
      if (!mounted || !stillSelected()) return;
      final page = DetailPage(
        DetailPageConfiguration(
          selectedFiles,
          0,
          "guest_view",
          guestIdentities: identities,
          galleryType: widget.type,
        ),
      );
      await localSettings.setOnGuestView(true);
      if (!mounted || !stillSelected()) {
        await localSettings.setOnGuestView(false);
        return;
      }
      routeToPage(context, page, forceCustomPageRoute: true).ignore();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (localSettings.isOnGuestView()) {
          Bus.instance.fire(GuestViewEvent(true, false));
        }
      });
    } else {
      await showErrorDialog(
        context,
        context.strings.noSystemLockFound,
        context.strings.guestViewEnablePreSteps,
      );
      if (!mounted || !stillSelected()) return;
    }
    widget.selectedFiles.clearAll();
  }

  Future<void> _onCreateCollageClicked() async {
    final files = widget.selectedFiles.files.toList();
    await widget.selectedFiles.identities?.verify(files);
    if (!mounted) return;
    final bool? result = await routeToPage(context, CollageCreatorPage(files));
    if (result != null && result) {
      widget.selectedFiles.clearAll();
    }
  }

  Future<int> _restoreFilesFromDeviceTrash(SelectedFiles selectedFiles) async {
    final localIDs = selectedFiles.files
        .map((f) => f.localID)
        .nonNulls
        .toList();
    final restoredIDs = <String>{};
    try {
      for (final batch in localIDs.chunks(batchSize)) {
        final result = await LocalMediaClient.instance.restoreFromTrash(batch);
        restoredIDs.addAll(result.affectedIDs);
        if (result.isCancelled) break;
      }
      return restoredIDs.length;
    } catch (e, s) {
      _logger.warning("_restoreFilesFromDeviceTrash failed:", e, s);
      rethrow;
    } finally {
      if (restoredIDs.isNotEmpty) {
        final restoredFiles = selectedFiles.files.where(
          (f) => restoredIDs.contains(f.localID),
        );
        selectedFiles.unSelectAll(restoredFiles.toSet());
        Bus.instance.fire(ForceReloadTrashPageEvent());
      }
    }
  }
}
