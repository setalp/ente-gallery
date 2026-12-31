import "dart:async";
import "dart:io";

import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/cupertino.dart";
import "package:flutter/material.dart";

class FileShareButton extends StatefulWidget {
  const FileShareButton({required this.onSendFile, super.key});

  final FutureOr<void> Function({required bool forceOptions}) onSendFile;

  @override
  State<FileShareButton> createState() => _FileShareButtonState();
}

class _FileShareButtonState extends State<FileShareButton> {
  bool _sharing = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: context.strings.share,
      onLongPressHint: context.strings.galleryShareOptions,
      child: IconButton(
        icon: Platform.isAndroid
            ? const HugeIcon(
                icon: HugeIcons.strokeRoundedShare08,
                color: Colors.white,
              )
            : const Icon(CupertinoIcons.share, color: Colors.white),
        onPressed: _share,
        onLongPress: () => _share(forceOptions: true),
      ),
    );
  }

  Future<void> _share({bool forceOptions = false}) async {
    if (_sharing) return;
    _sharing = true;
    try {
      await widget.onSendFile(forceOptions: forceOptions);
    } finally {
      _sharing = false;
    }
  }
}
