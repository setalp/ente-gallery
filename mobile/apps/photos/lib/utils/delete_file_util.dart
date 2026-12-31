import 'dart:io';

import 'package:ente_components/ente_components.dart';
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/files_updated_event.dart';
import "package:photos/events/force_reload_trash_page_event.dart";
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import "package:photos/service_locator.dart";
import 'package:photos/ui/components/buttons/button_widget.dart'
    show ButtonAction;
import 'package:photos/ui/notification/toast.dart';
import "package:photos/utils/device_info.dart";
import 'package:photos/utils/dialog_util.dart';

final _logger = Logger("DeleteFileUtil");

Future<List<EnteFile>> _deleteFilesOnDeviceOnly(
  BuildContext context,
  List<EnteFile> files,
  bool legacy,
) async {
  final ids = files.map((file) => file.localID!).toList();
  final removedIDs =
      (Platform.isAndroid && !legacy
              ? (await LocalMediaClient.instance.moveToTrash(ids)).affectedIDs
              : await PhotoManager.editor.deleteWithIds(ids))
          .toSet();
  if (removedIDs.isEmpty) return [];
  final deletedFiles = files
      .where((f) => removedIDs.contains(f.localID))
      .toList();
  await FilesDB.instance.deleteUnSyncedLocalFiles(removedIDs.toList());
  Bus.instance.fire(
    LocalPhotosUpdatedEvent(
      deletedFiles,
      type: EventType.deletedFromDevice,
      source: "deleteFilesOnDeviceOnly",
    ),
  );
  if (context.mounted) {
    final message = Platform.isAndroid && legacy
        ? context.strings.filesDeleted
        : context.strings.movedToTrash;
    showShortToast(context, message);
  }
  return deletedFiles;
}

Future<void> showConfirmEmptyTrashSheet(
  BuildContext context,
  List<EnteFile> files,
) async {
  final ids = files.map((file) => file.localID!).toList();
  var didDeleteDeviceTrash = false;

  Future<void> emptyTrash() async {
    try {
      final result = await _deleteDeviceTrashIDs(ids);
      didDeleteDeviceTrash =
          result.deletedIDs.isNotEmpty ||
          (result.hadMissingIDs && !result.wasCancelled);
    } catch (e, s) {
      _logger.severe("failed to empty device trash", e, s);
      if (context.mounted) {
        await showGenericErrorDialog(context: context, error: e);
      }
      rethrow;
    }
  }

  await showBottomSheetComponent<void>(
    context: context,
    useRootNavigator: Platform.isIOS,
    builder: (sheetContext) => BottomSheetComponent(
      title: sheetContext.strings.emptyTrashQuestion,
      message: sheetContext.strings.permDeleteWarning,
      illustration: Image.asset("assets/warning-red.png"),
      closeTooltip: sheetContext.strings.close,
      actions: [
        ButtonComponent(
          label: sheetContext.strings.empty,
          variant: ButtonComponentVariant.critical,
          dismissModalOnSuccess: true,
          onTap: emptyTrash,
        ),
      ],
    ),
  );

  if (didDeleteDeviceTrash && context.mounted) {
    await showMediaManagementHintSheet(context);
  }
}

const int _mediaStoreBatchLimit = 1900;

Future<void> showMediaManagementHintSheet(BuildContext context) async {
  final l10n = context.strings;
  if (!Platform.isAndroid) {
    return;
  }
  if (await isAndroidSDKVersionLowerThan(android12SDKINT)) {
    return;
  }
  if (await PhotoManager.canManageMedia()) {
    return;
  }
  if (localSettings.isMediaManagementHintDismissed) {
    return;
  }
  await localSettings.incrementMediaManagementHintDeleteAttempts();
  if (!localSettings.hasMediaManagementHintDeleteAttemptsReached()) {
    return;
  }
  if (!context.mounted) return;
  final shouldDismissHint = await showBottomSheetComponent<bool>(
    context: context,
    useRootNavigator: Platform.isIOS,
    builder: (sheetContext) => BottomSheetComponent(
      title: l10n.mediaManagementHintTitle,
      message: l10n.mediaManagementHintMessage,
      illustration: Image.asset("assets/ducky_smart_feature.png"),
      closeTooltip: l10n.close,
      closeResult: true,
      actions: [
        ButtonComponent(
          label: l10n.openSettings,
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            await PhotoManager.requestManageMedia();
            if (sheetContext.mounted) {
              Navigator.of(sheetContext).pop(false);
            }
          },
        ),
        ButtonComponent(
          label: l10n.skip,
          variant: ButtonComponentVariant.secondary,
          shouldSurfaceExecutionStates: false,
          onTap: () {
            Navigator.of(sheetContext).pop(true);
          },
        ),
      ],
    ),
  );
  if (shouldDismissHint == true) {
    await localSettings.resetMediaManagementHintDeleteAttempts();
    await localSettings.setMediaManagementHintDismissed();
  }
}

Future<void> showDeleteSheet(
  BuildContext context,
  Iterable<EnteFile> files, {
  SelectionIdentities? identities,
  required void Function(Set<EnteFile>) onDeleted,
  @visibleForTesting
  Future<List<EnteFile>> Function(BuildContext, List<EnteFile>)?
  deleteOnDeviceOnly,
}) async {
  final local = files.where((f) => f.localID != null).toList();
  final l10n = context.strings;
  if (local.isEmpty) {
    showShortToast(context, l10n.noDeviceThatCanBeDeleted);
    return;
  }

  identities ??= SelectionIdentities.capture(local);
  // Android 11+ requests confirmation itself unless we can manage media.
  final legacy = await isAndroidSDKVersionLowerThan(android11SDKINT);
  if (Platform.isAndroid && (legacy || await PhotoManager.canManageMedia())) {
    if (!context.mounted) return;
    final result = await showChoiceActionSheet(
      context,
      title: l10n.deleteItemsQuestion(count: local.length),
      body: legacy
          ? l10n.permanentlyDeleteFilesBody(count: local.length)
          : l10n.filesCanBeRestoredFromTrash(count: local.length),
      illustration: Image.asset("assets/warning-red.png"),
      firstButtonLabel: l10n.deleteFromDevice,
      secondButtonLabel: l10n.cancel,
      isCritical: true,
    );
    if (result?.action != ButtonAction.first) return;
  }
  var didDelete = false;
  // Each Android confirmation can leave the following batch waiting.
  for (final batch in local.chunks(
    legacy ? local.length : _mediaStoreBatchLimit,
  )) {
    try {
      await identities?.verify(batch);
      if (!context.mounted) return;
      final removed =
          await (deleteOnDeviceOnly?.call(context, batch) ??
              _deleteFilesOnDeviceOnly(context, batch, legacy));
      if (removed.isEmpty) break;
      onDeleted(removed.toSet());
      didDelete = true;
    } catch (error, stack) {
      _logger.warning("Could not delete selection", error, stack);
      if (context.mounted) {
        showShortToast(context, l10n.somethingWentWrongPleaseTryAgain);
      }
      return;
    }
  }
  if (didDelete && context.mounted) await showMediaManagementHintSheet(context);
}

Future<Set<String>> permanentlyDeleteFromDeviceTrash(
  BuildContext context,
  List<String> fileIDs,
) async {
  if (await PhotoManager.canManageMedia()) {
    if (!context.mounted) return {};
    final l10n = context.strings;
    final result = await showChoiceActionSheet(
      context,
      title: l10n.areYouSure,
      body: l10n.selectedItemsWillBePermanentlyDeletedAndCannotBeRecovered,
      illustration: Image.asset("assets/warning-red.png"),
      firstButtonLabel: l10n.yesDelete,
      secondButtonLabel: l10n.cancel,
      isCritical: true,
    );
    if (result?.action != ButtonAction.first) return {};
  }
  if (!context.mounted) return {};
  final (deletedIDs, error) = await _deleteFromDeviceTrash(fileIDs);
  if (deletedIDs.isNotEmpty && context.mounted) {
    await showMediaManagementHintSheet(context);
  }
  if (error != null && context.mounted) {
    await showGenericErrorDialog(context: context, error: error);
  }
  return deletedIDs;
}

Future<({Set<String> deletedIDs, bool hadMissingIDs, bool wasCancelled})>
_deleteDeviceTrashIDs(List<String> fileIDs, {Set<String>? deletedIDs}) async {
  final deleted = deletedIDs ?? <String>{};
  var hadMissingIDs = false;
  var wasCancelled = false;
  try {
    for (final batch in fileIDs.chunks(_mediaStoreBatchLimit)) {
      final result = await LocalMediaClient.instance.deleteAssets(batch);
      deleted.addAll(result.affectedIDs);
      if (result.missingIDs.isNotEmpty) {
        hadMissingIDs = true;
      }
      if (result.isCancelled) {
        wasCancelled = true;
        break;
      }
    }
    return (
      deletedIDs: deleted,
      hadMissingIDs: hadMissingIDs,
      wasCancelled: wasCancelled,
    );
  } finally {
    if (deleted.isNotEmpty || hadMissingIDs) {
      Bus.instance.fire(ForceReloadTrashPageEvent());
    }
  }
}

Future<(Set<String>, Object?)> _deleteFromDeviceTrash(
  List<String> fileIDs,
) async {
  final deletedIDs = <String>{};
  try {
    await _deleteDeviceTrashIDs(fileIDs, deletedIDs: deletedIDs);
    return (deletedIDs, null);
  } catch (e, s) {
    _logger.severe("failed to delete from device trash:", e, s);
    return (deletedIDs, e);
  }
}
