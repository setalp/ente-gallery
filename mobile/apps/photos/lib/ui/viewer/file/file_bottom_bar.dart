import "package:ente_components/hugeicons.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/utils/toast_util.dart";
import "package:flutter/cupertino.dart";
import "package:flutter/material.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/force_reload_trash_page_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import "package:photos/ui/viewer/file/file_share_button.dart";
import "package:photos/utils/delete_file_util.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/share_util.dart";

class FileBottomBar extends StatefulWidget {
  final EnteFile file;
  final Function(EnteFile) onFileRemoved;
  final ValueNotifier<bool> enableFullScreenNotifier;

  const FileBottomBar(
    this.file, {
    required this.onFileRemoved,
    required this.enableFullScreenNotifier,
    super.key,
  });

  @override
  FileBottomBarState createState() => FileBottomBarState();
}

class FileBottomBarState extends State<FileBottomBar> {
  final GlobalKey shareButtonKey = GlobalKey();
  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final List<Widget> children = [];
    if (file.isTrash) {
      _addTrashOptions(children);
    } else {
      children.add(
        Tooltip(
          message: context.strings.delete,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: IconButton(
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedDelete02,
                color: Colors.white,
              ),
              onPressed: () async {
                await _showSingleFileDeleteSheet(widget.file);
              },
            ),
          ),
        ),
      );

      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: FileShareButton(
            key: shareButtonKey,
            onSendFile: ({required forceOptions}) => share(
              context,
              [file],
              identities: DetailsSheetPager.maybeOf(context)?.identities,
              shareButtonKey: shareButtonKey,
              forceOptions: forceOptions,
            ),
          ),
        ),
      );
    }
    return ValueListenableBuilder(
      valueListenable: widget.enableFullScreenNotifier,
      builder: (BuildContext context, bool isFullScreen, _) {
        return IgnorePointer(
          ignoring: isFullScreen,
          child: AnimatedOpacity(
            opacity: isFullScreen ? 0 : 1,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeInOut,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                left: false,
                right: false,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: children,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showSingleFileDeleteSheet(EnteFile file) async {
    await showSingleFileDeleteSheet(
      context,
      file,
      onFileRemoved: widget.onFileRemoved,
    );
  }

  void _addTrashOptions(List<Widget> children) {
    children.add(
      Tooltip(
        message: context.strings.restore,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: IconButton(
            icon: const Icon(CupertinoIcons.gobackward, color: Colors.white),
            onPressed: () {
              _restoreFromDeviceTrash()
                  .then((didRestore) {
                    if (!didRestore || !mounted) return;
                    showToast(context, context.strings.restoredItems(count: 1));
                  })
                  .onError((e, s) {
                    if (!mounted) return;
                    showGenericErrorDialog(context: context, error: e).ignore();
                  });
            },
          ),
        ),
      ),
    );

    children.add(
      Tooltip(
        message: context.strings.delete,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: IconButton(
            icon: const HugeIcon(
              icon: HugeIcons.strokeRoundedDelete02,
              color: Colors.white,
            ),
            onPressed: () async {
              final deletedIDs = await permanentlyDeleteFromDeviceTrash(
                context,
                [widget.file.localID!],
              );
              if (deletedIDs.isNotEmpty) {
                await widget.onFileRemoved(widget.file);
              }
            },
          ),
        ),
      ),
    );
  }

  Future<bool> _restoreFromDeviceTrash() async {
    final localID = widget.file.localID;
    if (localID == null) return false;
    final result = await LocalMediaClient.instance.restoreFromTrash([localID]);
    if (result.affectedIDs.isEmpty) return false;
    Bus.instance.fire(ForceReloadTrashPageEvent());
    await widget.onFileRemoved(widget.file);
    return true;
  }
}
