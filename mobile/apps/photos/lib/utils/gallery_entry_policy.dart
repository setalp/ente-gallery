// Entry points accepted by the gallery. Remote album/account links must never
// be interpreted as local files or notification destinations.
bool isLocalGalleryMedia(String path, String? mimeType) {
  if (mimeType == null ||
      !(mimeType.startsWith("image/") || mimeType.startsWith("video/"))) {
    return false;
  }
  return isLocalGalleryMediaSource(path);
}

// Native players bypass Dart's HTTP client, so validate their sources too.
bool isLocalGalleryMediaSource(String path) {
  final uri = Uri.tryParse(path);
  if (uri == null) return false;
  return (uri.scheme.isEmpty && path.startsWith("/")) ||
      (uri.scheme == "file" && uri.host.isEmpty && uri.path.startsWith("/")) ||
      (uri.scheme == "content" && uri.host.isNotEmpty);
}

bool isOnThisDayNotification(String? payload) {
  // SmartMemory IDs use newID("onThisDay"), followed by 22 alphanumerics.
  return payload != null &&
      RegExp(r"^onThisDay_[A-Za-z0-9]{22}$").hasMatch(payload);
}
