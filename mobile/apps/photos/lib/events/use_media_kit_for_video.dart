import "package:photos/events/event.dart";

class UseMediaKitForVideo extends Event {
  final String fileTag;
  UseMediaKitForVideo(this.fileTag);
}
