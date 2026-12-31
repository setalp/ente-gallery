import "package:flutter/widgets.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/selected_files.dart";

class DetailsSheetPager extends InheritedWidget {
  final List<EnteFile> files;
  final ValueChanged<EnteFile>? onFileChanged;
  final SelectionIdentities? identities;

  const DetailsSheetPager({
    super.key,
    required this.files,
    required this.identities,
    required this.onFileChanged,
    required super.child,
  });

  static DetailsSheetPager? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DetailsSheetPager>();

  @override
  bool updateShouldNotify(DetailsSheetPager oldWidget) => false;
}
