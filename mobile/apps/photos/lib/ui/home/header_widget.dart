import 'package:flutter/material.dart';
import "package:photos/ui/home/memories/memories_strip.dart";
import 'package:photos/ui/home/status_bar_widget.dart';

class HeaderWidget extends StatelessWidget {
  const HeaderWidget({super.key});

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [StatusBarWidget(), MemoriesStripWidget()],
    );
  }
}
