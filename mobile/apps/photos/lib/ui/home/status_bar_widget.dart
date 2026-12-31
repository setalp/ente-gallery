import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/notification_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/ui/components/home_header_widget.dart";

const double kContainerHeight = 36;

class StatusBarWidget extends StatefulWidget {
  const StatusBarWidget({super.key});

  @override
  State<StatusBarWidget> createState() => _StatusBarWidgetState();
}

class _StatusBarWidgetState extends State<StatusBarWidget> {
  late StreamSubscription<SyncStatusUpdate> _subscription;
  late StreamSubscription<NotificationEvent> _notificationSubscription;
  SyncStatus? _status;

  @override
  void initState() {
    super.initState();
    _status = SyncService.instance.getLastSyncStatusEvent()?.status;
    _subscription = Bus.instance.on<SyncStatusUpdate>().listen((event) {
      if (mounted) setState(() => _status = event.status);
    });
    _notificationSubscription = Bus.instance.on<NotificationEvent>().listen((
      _,
    ) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _subscription.cancel();
    _notificationSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        HomeHeaderWidget(
          centerWidget: _status == SyncStatus.startedFirstGalleryImport
              ? RefreshIndicatorWidget(context.strings.loadingGallery)
              : SvgPicture.asset(
                  "assets/ente-branding.svg",
                  height: 15,
                  colorFilter: ColorFilter.mode(
                    Theme.of(context).brightness == Brightness.light
                        ? Colors.black
                        : Colors.white,
                    BlendMode.srcIn,
                  ),
                ),
        ),
        if (_status == SyncStatus.error)
          _bannerPadding(
            BannerComponent(
              title: context.strings.somethingWentWrong,
              subtitle: context.strings.retry,
              state: BannerComponentState.warning,
              onTap: () async {
                await SyncService.instance.sync();
              },
            ),
          ),
      ],
    );
  }
}

Widget _bannerPadding(Widget child) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: child,
  );
}

class RefreshIndicatorWidget extends StatelessWidget {
  static const _inProgressIcon = CircularProgressIndicator(
    strokeWidth: 2,
    valueColor: AlwaysStoppedAnimation<Color>(Color.fromRGBO(45, 194, 98, 1.0)),
  );

  final String text;

  const RefreshIndicatorWidget(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: kContainerHeight,
      alignment: Alignment.center,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  width: 22,
                  height: 22,
                  child: _inProgressIcon,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 0, 0),
                  child: Text(text),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
