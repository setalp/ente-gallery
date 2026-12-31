import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:media_extension/media_extension_action_types.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/ui/viewer/actions/file_viewer.dart";
import "package:photos/ui/viewer/file/external_video_viewer.dart";
import "package:photos/utils/gallery_entry_policy.dart";

void main() {
  test("opening a local image or video does not require backup", () {
    for (final path in [
      "/storage/emulated/0/DCIM/photo.jpg",
      "file:///storage/emulated/0/DCIM/photo.jpg",
      "content://media/external/video/media/123",
    ]) {
      expect(isLocalGalleryMedia(path, "image/jpeg"), isTrue);
      expect(isLocalGalleryMedia(path, "video/mp4"), isTrue);
      expect(isLocalGalleryMedia(path, "text/plain"), isFalse);
      expect(isLocalGalleryMedia(path, null), isFalse);
    }
  });

  test("remote and malformed inputs cannot enter the local file viewer", () {
    for (final path in [
      "https://albums.ente.io/album.jpg",
      "https://example.com/video.mp4",
      "ente://login",
      "file://remote/photo.jpg",
      "content:///missing-provider",
      "relative/photo.jpg",
      "http://[invalid",
      "",
    ]) {
      expect(isLocalGalleryMedia(path, "image/jpeg"), isFalse, reason: path);
    }
  });

  testWidgets("external VIEW cannot pass a remote URI to the player", (
    tester,
  ) async {
    final service = AppLifecycleService.instance;
    final previous = service.mediaExtensionAction;
    addTearDown(() => service.setMediaExtensionAction(previous));
    service.setMediaExtensionAction(
      MediaExtentionAction(
        action: IntentAction.view,
        type: MediaType.video,
        data: "https://example.com/video.mp4",
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: FileViewer()));
    await tester.pump();
    expect(find.byType(ExternalVideoViewer), findsNothing);
    expect(find.byIcon(Icons.error), findsOneWidget);
  });

  test("only local memory notifications can navigate", () {
    expect(isOnThisDayNotification("onThisDay_0123456789ABCDEFGHIJKL"), isTrue);
    for (final payload in [
      null,
      "",
      "ente://feed",
      "ente://ritual?ritualId=123",
      "ente://album?collectionID=123",
      "onThisDay_not-a-memory",
      "https://example.com/onThisDay_0123456789ABCDEFGHIJKL",
      "birthday_person",
      "http://[invalid",
    ]) {
      expect(isOnThisDayNotification(payload), isFalse, reason: payload);
    }
  });

  test(
    "native playback accepts local sources and rejects network protocols",
    () {
      for (final path in [
        "/storage/emulated/0/DCIM/video.mp4",
        "file:///storage/emulated/0/DCIM/video.mp4",
        "content://media/external/video/media/123",
      ]) {
        expect(isLocalGalleryMediaSource(path), isTrue, reason: path);
      }
      for (final path in [
        "https://example.com/video.mp4",
        "http://127.0.0.1:8080/cloud-stream",
        "rtsp://example.com/video",
        "smb://example.com/video.mp4",
        "file://example.com/video.mp4",
        "relative.mp4",
        "",
      ]) {
        expect(isLocalGalleryMediaSource(path), isFalse, reason: path);
      }
    },
  );
}
