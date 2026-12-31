import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/ui/collections/device/device_folder_list_item.dart';
import 'package:photos/ui/components/thumbnail_list_item.dart';
import 'package:photos/ui/device_folders/folders_section.dart' show FolderCover;

String folderError(BuildContext context, Object error) =>
    error is PlatformException
    ? error.message ?? context.strings.galleryFolderAccessError
    : context.strings.galleryFolderAccessError;

Future<MediaFolder?> showCreateFolder(
  BuildContext context, {
  String? initialName,
  DeviceFolderService? service,
}) => showBottomSheetComponent<MediaFolder>(
  context: context,
  isDismissible: false,
  enableDrag: false,
  builder: (_) => _FolderNameSheet(
    service ?? DeviceFolderService.instance,
    initialName: initialName,
  ),
);

Future<FolderMutationResult?> showRenameFolder(
  BuildContext context,
  MediaFolder folder, {
  DeviceFolderService? service,
}) => showBottomSheetComponent<FolderMutationResult>(
  context: context,
  isDismissible: false,
  enableDrag: false,
  builder: (_) =>
      _FolderNameSheet(service ?? DeviceFolderService.instance, folder: folder),
);

class _FolderNameSheet extends StatefulWidget {
  const _FolderNameSheet(this.service, {this.folder, this.initialName});
  final DeviceFolderService service;
  final MediaFolder? folder;
  final String? initialName;
  @override
  State<_FolderNameSheet> createState() => _FolderNameSheetState();
}

class _FolderNameSheetState extends State<_FolderNameSheet> {
  late String _name = widget.folder?.name ?? widget.initialName ?? '';
  late final _volumes = widget.folder == null
      ? widget.service.client.volumes()
      : null;
  bool _busy = false;
  String? _error;
  String? _volume;

  bool get _canSubmit =>
      !_busy &&
      _name.trim().isNotEmpty &&
      _name.trim().toLowerCase() != widget.folder?.name.toLowerCase();

  String _selectedVolume(List<DeviceStorageVolume> volumes) =>
      _volume ??
      (volumes.any((v) => v.id == 'external_primary')
          ? 'external_primary'
          : volumes.first.id);

  Future<void> _submit(List<DeviceStorageVolume> volumes) async {
    final folder = widget.folder;
    if (!_canSubmit || (folder == null && volumes.isEmpty)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Object result;
      if (folder == null) {
        result = await widget.service.create(
          _name.trim(),
          volume: _selectedVolume(volumes),
        );
      } else {
        final preview = await widget.service.client.prepareMutation(
          folder,
          action: 'rename',
          name: _name.trim(),
        );
        if (!mounted) return;
        if (preview.merge) {
          final confirmed = await confirmGalleryAction(
            context,
            title: context.strings.mergeWithExisting,
            message: context.strings.galleryDestination(
              location: preview.destination!.location,
            ),
            label: context.strings.merge,
          );
          if (!mounted) return;
          if (confirmed != true) {
            setState(() => _busy = false);
            return;
          }
        }
        result = await widget.service.mutate(preview);
      }
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = folderError(context, e);
        });
      }
    }
  }

  Future<void> _chooseStorage(List<DeviceStorageVolume> volumes) async {
    final selected = await showBottomSheetComponent<String>(
      context: context,
      builder: (context) => BottomSheetComponent(
        title: context.strings.storage,
        content: MenuGroupComponent(
          items: [
            for (final volume in volumes)
              MenuComponent(
                title: volume.name,
                selected: volume.id == _selectedVolume(volumes),
                onTap: () => Navigator.pop(context, volume.id),
              ),
          ],
        ),
      ),
    );
    if (selected != null && mounted) setState(() => _volume = selected);
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<List<DeviceStorageVolume>>(
        future: _volumes,
        builder: (context, snapshot) {
          final volumes = snapshot.data ?? const <DeviceStorageVolume>[];
          final creating = widget.folder == null;
          final strings = context.strings;
          return PopScope(
            canPop: !_busy,
            child: BottomSheetComponent(
              title: creating
                  ? strings.galleryCreateFolder
                  : strings.galleryRenameFolder,
              isKeyboardAware: true,
              isScrollable: true,
              shrinkWrap: true,
              showCloseButton: !_busy,
              closeTooltip: strings.close,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextInputComponent(
                    initialValue: widget.folder?.name ?? widget.initialName,
                    hintText: strings.galleryFolderName,
                    isClearable: true,
                    textCapitalization: TextCapitalization.sentences,
                    autofocus: true,
                    maxLength: 100,
                    isDisabled: _busy,
                    message: _error,
                    messageType: _error == null
                        ? TextInputComponentMessageType.helper
                        : TextInputComponentMessageType.error,
                    onChanged: (value) {
                      if (_name == value) return;
                      setState(() {
                        _name = value;
                        _error = null;
                      });
                    },
                    onSubmit: (_) => _submit(volumes),
                  ),
                  if (creating && volumes.length != 1) ...[
                    const SizedBox(height: Spacing.lg),
                    if (snapshot.hasError)
                      Text(folderError(context, snapshot.error!))
                    else if (!snapshot.hasData)
                      const LoadingComponent()
                    else if (volumes.isEmpty)
                      Text(strings.galleryNoWritableStorage)
                    else
                      MenuComponent(
                        title: strings.storage,
                        subtitle: volumes
                            .firstWhere((v) => v.id == _selectedVolume(volumes))
                            .name,
                        isDisabled: _busy,
                        onTap: () => _chooseStorage(volumes),
                      ),
                  ],
                ],
              ),
              actions: [
                ButtonComponent(
                  label: creating ? strings.create : strings.rename,
                  isBusy: _busy,
                  isDisabled: !_canSubmit || (creating && volumes.isEmpty),
                  onTap: () => _submit(volumes),
                  shouldSurfaceExecutionStates: false,
                ),
              ],
            ),
          );
        },
      );
}

Future<bool?> chooseFolderTransferMode(BuildContext context) =>
    showBottomSheetComponent<bool>(
      context: context,
      builder: (context) => BottomSheetComponent(
        title: context.strings.galleryAddToFolder,
        content: MenuGroupComponent(
          items: [
            MenuComponent(
              title: context.strings.galleryMove,
              subtitle: context.strings.galleryMoveFolderDescription,
              leading: const HugeIcon(icon: HugeIcons.strokeRoundedImageUpload),
              onTap: () => Navigator.pop(context, false),
            ),
            MenuComponent(
              title: context.strings.galleryCopy,
              subtitle: context.strings.galleryCopyFolderDescription,
              leading: const HugeIcon(icon: HugeIcons.strokeRoundedCopy01),
              onTap: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );

Future<FolderTransferResult?> showFolderPicker(
  BuildContext context,
  List<EnteFile> files, {
  bool? copy,
  SelectionIdentities? identities,
  String? suggestedName,
  DeviceFolderService? service,
  ValueChanged<EnteFile>? onMoved,
}) async {
  if (files.isEmpty) return null;
  final ids = files.map((f) => f.localID).nonNulls.toList();
  if (ids.length != files.length) {
    showToastComponent(context, context.strings.devicePickerSelectionChanged);
    return null;
  }
  final selection = await (identities ?? (SelectionIdentities()..add(files)))
      .snapshot(ids);
  if (!context.mounted) return null;
  final operation = copy ?? await chooseFolderTransferMode(context);
  if (operation == null || !context.mounted) return null;
  final result = await showBottomSheetComponent<FolderTransferResult>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _FolderPicker(
      selection,
      operation,
      service ?? DeviceFolderService.instance,
      suggestedName,
    ),
  );
  if (!operation && result != null && onMoved != null && context.mounted) {
    for (final file in files) {
      if (result.transferred.containsKey(file.localID)) onMoved(file);
    }
  }
  return result;
}

Future<void> _showFolderNotice(
  BuildContext context,
  String title,
  String message,
) => showBottomSheetComponent<void>(
  context: context,
  builder: (context) => BottomSheetComponent(
    title: title,
    message: message,
    isScrollable: true,
    shrinkWrap: true,
    actions: [
      ButtonComponent(
        label: context.strings.ok,
        onTap: () => Navigator.pop(context),
      ),
    ],
  ),
);

Future<void> showFolderTransferResult(
  BuildContext context,
  FolderTransferResult result, {
  required bool copy,
}) async {
  if (result.cancelled) {
    showToastComponent(context, context.strings.galleryOperationCancelled);
  } else if (result.failed.isNotEmpty) {
    await _showFolderNotice(
      context,
      context.strings.galleryTransferIncomplete,
      [
        copy
            ? context.strings.galleryItemsCopied(
                count: result.transferred.length,
              )
            : context.strings.galleryItemsMoved(
                count: result.transferred.length,
              ),
        ...result.failed.values.toSet(),
        if (result.retainedCopies.isNotEmpty)
          context.strings.galleryRetainedCopies(
            count: result.retainedCopies.length,
          ),
      ].join('\n\n'),
    );
  } else {
    final count = result.transferred.length;
    showToastComponent(
      context,
      count == 0
          ? context.strings.galleryAlreadyInFolder
          : (copy
                ? context.strings.galleryItemsCopied(count: count)
                : context.strings.galleryItemsMoved(count: count)),
    );
  }
}

Future<MediaFolder?> selectDeviceFolder(
  BuildContext context, {
  String? suggestedName,
}) => showBottomSheetComponent<MediaFolder>(
  context: context,
  builder: (_) => _FolderPicker(
    const {},
    false,
    DeviceFolderService.instance,
    suggestedName,
  ),
);

class _FolderPicker extends StatefulWidget {
  const _FolderPicker(
    this.identities,
    this.copy,
    this.service,
    this.suggestedName,
  );
  final Map<String, String?> identities;
  final bool copy;
  final DeviceFolderService service;
  final String? suggestedName;
  @override
  State<_FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<_FolderPicker> {
  Future<List<DeviceCollection>> _destinations() async {
    final folders = await widget.service.list(
      destinationFor: widget.identities.isEmpty
          ? null
          : widget.identities.keys.toList(),
    );
    folders.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return folders.map(DeviceCollection.fromFolder).toList();
  }

  late Future<List<DeviceCollection>> _folders = _destinations();
  String _query = '';
  bool _busy = false;
  String? _error;
  Future<void> _choose(MediaFolder? folder) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      folder ??= await showCreateFolder(
        context,
        initialName: _query.isEmpty ? widget.suggestedName : _query,
        service: widget.service,
      );
      if (folder == null || !mounted) return;
      if (widget.identities.isEmpty) {
        Navigator.pop(context, folder);
        return;
      }
      final result = await widget.service.transfer(
        widget.identities,
        folder,
        copy: widget.copy,
      );
      if (!mounted) return;
      await showFolderTransferResult(context, result, copy: widget.copy);
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (mounted) setState(() => _error = folderError(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: BottomSheetComponent(
      title: widget.identities.isEmpty
          ? context.strings.selectFolder
          : widget.copy
          ? context.strings.galleryCopyToFolder
          : context.strings.galleryMoveToFolder,
      showCloseButton: !_busy,
      closeTooltip: context.strings.close,
      isKeyboardAware: true,
      content: Flexible(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .65,
          child: Column(
            children: [
              TextInputComponent(
                hintText: context.strings.gallerySearchFolders,
                prefix: HugeIcon(
                  icon: HugeIcons.strokeRoundedSearch01,
                  size: 18,
                  color: context.componentColors.textLight,
                ),
                onChanged: (value) => setState(() => _query = value.trim()),
                isClearable: true,
                shouldUnfocusOnClearOrSubmit: true,
                isDisabled: _busy,
              ),
              const SizedBox(height: Spacing.lg),
              if (_busy) const LoadingComponent(),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyles.body.copyWith(
                    color: context.componentColors.textLight,
                  ),
                ),
              Expanded(
                child: FutureBuilder<List<DeviceCollection>>(
                  future: _folders,
                  builder: _buildDestinations,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildDestinations(
    BuildContext context,
    AsyncSnapshot<List<DeviceCollection>> snapshot,
  ) {
    if (snapshot.hasError) {
      return ListView(
        children: [
          Text(folderError(context, snapshot.error!)),
          ButtonComponent(
            label: context.strings.retry,
            isDisabled: _busy,
            onTap: () => setState(() => _folders = _destinations()),
          ),
        ],
      );
    }
    if (!snapshot.hasData) return const Center(child: LoadingComponent());
    final query = _query.toLowerCase();
    final folders = query.isEmpty
        ? snapshot.data!
        : snapshot.data!.where((f) => f.matchesQuery(query)).toList();
    final showCreate = query.isEmpty || folders.isEmpty;
    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: folders.length + (showCreate ? 1 : 0),
      separatorBuilder: (_, _) =>
          const SizedBox(height: ThumbnailListItem.defaultItemSpacing),
      itemBuilder: (context, index) {
        if (showCreate && index == 0) {
          final colors = context.componentColors;
          return ThumbnailListItem(
            onTap: _busy ? null : () => _choose(null),
            leading: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: colors.strokeDark),
                borderRadius: BorderRadius.circular(
                  ThumbnailListItem.defaultLeadingRadius,
                ),
              ),
              child: Center(
                child: Image.asset(
                  'assets/new_album_icon.png',
                  width: 20,
                  height: 20,
                ),
              ),
            ),
            title: Text(
              context.strings.galleryCreateFolder,
              style: TextStyles.body.copyWith(color: colors.textLight),
            ),
          );
        }
        final collection = folders[showCreate ? index - 1 : index];
        final folder = collection.folder!;
        final problem = folder.transferProblem;
        return DeviceFolderListItem(
          collection,
          key: ValueKey(folder.id),
          coverWidget: FolderCover(
            folder.name,
            folder.coverID,
            borderRadius: ThumbnailListItem.defaultLeadingRadius,
          ),
          subtitle: problem == null
              ? folder.location
              : '${folder.location}\n$problem',
          isDisabled: _busy || problem != null,
          onTap: () => _choose(folder),
        );
      },
    );
  }
}

Future<bool?> confirmGalleryAction(
  BuildContext context, {
  required String title,
  required String message,
  required String label,
}) => showBottomSheetComponent<bool>(
  context: context,
  builder: (context) => BottomSheetComponent(
    title: title,
    isScrollable: true,
    shrinkWrap: true,
    message: message,
    actions: [
      ButtonComponent(
        label: label,
        variant: ButtonComponentVariant.critical,
        onTap: () => Navigator.pop(context, true),
      ),
      ButtonComponent(
        label: context.strings.cancel,
        variant: ButtonComponentVariant.secondary,
        onTap: () => Navigator.pop(context, false),
      ),
    ],
  ),
);

Future<FolderMutationResult?> showDeleteFolder(
  BuildContext context,
  MediaFolder folder, {
  DeviceFolderService? service,
}) async {
  final folders = service ?? DeviceFolderService.instance;
  final checking = showLoadingComponent(context, context.strings.pleaseWait);
  final FolderMutationPreview preview;
  try {
    preview = await folders.client.prepareMutation(folder, action: 'trash');
  } finally {
    await checking.hide();
  }
  if (!context.mounted) return null;
  final confirmed = await confirmGalleryAction(
    context,
    title: context.strings.galleryDeleteFolderQuestion(name: folder.name),
    message: preview.count == 0
        ? context.strings.galleryDeleteEmptyFolderDescription
        : context.strings.galleryDeleteFolderDescription(count: preview.count),
    label: preview.count == 0
        ? context.strings.galleryDeleteFolder
        : context.strings.galleryMoveToTrash,
  );
  if (confirmed != true || !context.mounted) return null;
  final loading = showLoadingComponent(context, context.strings.pleaseWait);
  try {
    return await folders.mutate(preview);
  } finally {
    await loading.hide();
  }
}

Future<void> showFolderMutationResult(
  BuildContext context,
  FolderMutationResult result, {
  required bool rename,
}) async {
  final message = result.cancelled
      ? context.strings.galleryOperationCancelled
      : result.completed
      ? (rename
            ? context.strings.galleryFolderRenamed
            : result.directoryRemoved
            ? context.strings.galleryFolderDeleted
            : result.message)
      : [
          result.message,
          ...result.failed.values.toSet(),
          if (result.destination != null)
            context.strings.galleryDestination(
              location: result.destination!.location,
            ),
        ].join('\n\n');
  if (result.completed || result.cancelled) {
    showToastComponent(context, message);
  } else {
    await _showFolderNotice(
      context,
      context.strings.galleryFolderOperationUnfinished,
      message,
    );
  }
}
