import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/viewer/gallery/device/device_folder_page.dart';
import 'package:photos/ui/viewer/gallery/empty_state.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart';

class FolderPage extends StatefulWidget {
  const FolderPage(this.folder, {this.coverHeroTag, super.key});
  final MediaFolder folder;
  final String? coverHeroTag;
  @override
  State<FolderPage> createState() => _FolderPageState();
}

class _FolderPageState extends State<FolderPage> {
  final _service = DeviceFolderService.instance;
  late MediaFolder _folder = widget.folder;
  bool _busy = false;
  String? _error;

  Future<FileLoadResult> _load(
    int start,
    int end, {
    int? limit,
    bool? asc,
  }) async {
    try {
      final result = await _service.loadFiles(
        start,
        end,
        folder: _folder,
        limit: limit,
        asc: asc,
      );
      if (mounted && _error != null) setState(() => _error = null);
      return result;
    } catch (e) {
      if (mounted) setState(() => _error = folderError(context, e));
      return FileLoadResult([], false);
    }
  }

  Future<void> _manage(String action) async {
    if (_busy) return;
    if (action == 'refresh') {
      Bus.instance.fire(LocalPhotosUpdatedEvent([], source: 'folder_refresh'));
      return;
    }
    setState(() => _busy = true);
    try {
      final rename = action == 'rename';
      final result = rename
          ? await showRenameFolder(context, _folder, service: _service)
          : await showDeleteFolder(context, _folder, service: _service);
      if (result == null || !mounted) return;
      await showFolderMutationResult(context, result, rename: rename);
      if (!mounted) return;
      if (result.completed) {
        if (rename && result.destination != null) {
          setState(() => _folder = result.destination!);
        } else if (!rename) {
          Navigator.pop(context);
        }
      }
    } catch (e) {
      if (mounted) {
        showToastComponent(context, folderError(context, e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: DeviceFolderPage(
      DeviceCollection.fromFolder(_folder),
      key: ValueKey(_folder.id),
      coverHeroTag: widget.coverHeroTag,
      loader: _load,
      subtitle: _folder.location,
      isBusy: _busy,
      actionsBuilder: ({required bool onCover, Color? foregroundColor}) => [
        _folderMenuAction(
          context,
          onCover: onCover,
          foregroundColor: foregroundColor,
          onSelected: _manage,
        ),
      ],
      emptyState: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: EmptyState(text: _error ?? context.strings.galleryEmptyFolder),
        ),
      ),
    ),
  );
}

Widget _folderMenuAction(
  BuildContext context, {
  required bool onCover,
  required Color? foregroundColor,
  required Future<void> Function(String) onSelected,
}) {
  final overflowMenuAction = onCover
      ? galleryAppBarActionsSheetAction
      : galleryAppBarPopupMenuAction;
  final strings = context.strings;
  final warning = context.componentColors.warning;
  return overflowMenuAction<String>(
    tooltip: strings.more,
    icon: HugeIcon(
      icon: HugeIcons.strokeRoundedMoreVertical,
      color: foregroundColor,
    ),
    onSelected: onSelected,
    optionsBuilder: () => [
      EntePopupMenuOption(
        value: 'rename',
        label: strings.galleryRenameFolder,
        leadingWidget: const HugeIcon(
          icon: HugeIcons.strokeRoundedEdit03,
          size: IconSizes.small,
        ),
      ),
      EntePopupMenuOption(
        value: 'refresh',
        label: strings.galleryRefresh,
        leadingWidget: const HugeIcon(
          icon: HugeIcons.strokeRoundedRefresh,
          size: IconSizes.small,
        ),
      ),
      EntePopupMenuOption(
        value: 'delete',
        label: strings.galleryDeleteFolder,
        labelColor: warning,
        leadingWidget: HugeIcon(
          icon: HugeIcons.strokeRoundedDelete01,
          size: IconSizes.small,
          color: warning,
        ),
      ),
    ],
  );
}
