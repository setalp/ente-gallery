import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/ui/tabs/albums/empty_states/empty_state_layout.dart";

class OnDeviceEmptyState extends StatelessWidget {
  const OnDeviceEmptyState({super.key});

  @override
  Widget build(BuildContext context) => EmptyStateLayout(
    assetPath: "assets/on_device_empty.png",
    assetHeight: 142.3,
    title: context.strings.noPhotosFoundHere,
    description: context.strings.startSnappingYourPhotosWillShowUpHere,
    descriptionWidth: 299,
  );
}
