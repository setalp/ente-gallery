import 'dart:io';

import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/app_navigation_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/components/buttons/button_widget.dart';
import 'package:photos/ui/components/models/button_type.dart';
import 'package:photos/ui/sharing/share_options_sheet.dart';
import 'package:photos/utils/dialog_util.dart';
import 'package:photos/utils/share_prepare.dart';
import 'package:share_plus/share_plus.dart';

final _logger = Logger("ShareUtil");

Future<void> share(
  BuildContext context,
  List<EnteFile> files, {
  SelectionIdentities? identities,
  GlobalKey? shareButtonKey,
  bool forceOptions = false,
}) async {
  if (files.isEmpty) return;
  identities ??= SelectionIdentities.capture(files);
  Directory? batch;
  try {
    final origin = shareButtonRect(context, shareButtonKey);
    final mode = await chooseShareMode(
      context,
      itemCount: files.length,
      forceOptions: forceOptions,
    );
    if (!context.mounted || mode == null) return;
    final changed = await identities?.changed(files);
    final available = changed == null || changed.isEmpty
        ? files
        : files.where((file) => !changed.contains(file)).toList();
    if (!context.mounted || !canShareAttachment(context)) return;
    if (available.isNotEmpty &&
        (mode == ShareMode.withoutMetadata ||
            (Platform.isAndroid && available.length > 1))) {
      batch = await Directory(
        Configuration.instance.getTempDirectory(),
      ).createTemp('share_');
      if (!context.mounted) return;
    }
    final paths = await prepareShareFiles(
      context,
      available,
      mode: mode,
      batchDir: batch,
    );
    if (paths == null) return;
    var confirmed = files.length;
    while (true) {
      // Preparation and the confirmation dialog both allow time for a remount.
      if (identities != null && paths.isNotEmpty) {
        final stale = await identities.changed(paths.keys.toList());
        paths.removeWhere((file, _) => stale.contains(file));
      }
      if (!context.mounted || !canShareAttachment(context)) return;
      if (paths.length == confirmed) break;
      final strings = context.strings;
      final title = strings.galleryShareFailed(
        count: files.length - paths.length,
      );
      if (paths.isEmpty) {
        await showErrorDialog(context, title, strings.galleryShareNone);
        return;
      }
      final choice = await showChoiceDialog(
        context,
        title: title,
        body: strings.gallerySharePartial,
        firstButtonLabel: strings.shareItemCount(count: paths.length),
        secondButtonLabel: strings.cancel,
        firstButtonType: ButtonType.primary,
      );
      if (choice?.action != ButtonAction.first) return;
      confirmed = paths.length;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: paths.values.map(XFile.new).toList(),
        sharePositionOrigin: origin,
      ),
    );
    // Android's share_plus provider serves its own copies.
    if (!Platform.isAndroid) batch = null;
  } catch (e, s) {
    _logger.severe("failed to complete system share ${files.length}", e, s);
    if (!context.mounted || !canShareAttachment(context)) return;
    await showGenericErrorDialog(context: context, error: e);
  } finally {
    batch?.delete(recursive: true).ignore();
  }
}

bool canShareAttachment(BuildContext context) =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    (ModalRoute.isCurrentOf(context) ?? true) &&
    !AppNavigationService.instance.isGuestViewActive &&
    !(AppLock.of(context)?.isHidingContent ?? false);

Rect shareButtonRect(BuildContext context, GlobalKey? shareButtonKey) {
  Size size = MediaQuery.sizeOf(context);
  final RenderObject? renderObject = shareButtonKey?.currentContext
      ?.findRenderObject();
  RenderBox? renderBox;
  if (renderObject != null && renderObject is RenderBox) {
    renderBox = renderObject;
  }
  if (renderBox == null) {
    return Rect.fromLTWH(0, 0, size.width, size.height / 2);
  }
  size = renderBox.size;
  final Offset position = renderBox.localToGlobal(Offset.zero);
  return Rect.fromCenter(
    center: position + Offset(size.width / 2, size.height / 2),
    width: size.width,
    height: size.height,
  );
}

Future<ShareResult> shareText(
  String text, {
  BuildContext? context,
  GlobalKey? key,
}) async {
  try {
    final sharePosOrigin = _sharePosOrigin(context, key);
    return await SharePlus.instance.share(
      ShareParams(text: text, sharePositionOrigin: sharePosOrigin),
    );
  } catch (e, s) {
    _logger.severe("failed to share text", e, s);
    return ShareResult.unavailable;
  }
}

// iPad share sheets require a source rectangle.
Rect _sharePosOrigin(BuildContext? context, GlobalKey? key) {
  late final Rect rect;
  if (context != null) {
    rect = shareButtonRect(context, key);
  } else {
    rect = const Offset(20.0, 20.0) & const Size(10, 10);
  }
  return rect;
}
