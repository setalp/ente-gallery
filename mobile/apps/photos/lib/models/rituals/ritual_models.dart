import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:flutter/material.dart";

class Ritual {
  Ritual({
    required this.id,
    required this.title,
    required this.daysOfWeek, // Sunday-first ordering of length 7
    required this.timeOfDay,
    required this.remindersEnabled,
    required this.folder,
  });

  final String id;
  final String title;
  final List<bool> daysOfWeek;
  final TimeOfDay timeOfDay;
  final bool remindersEnabled;
  final MediaFolder folder;

  Ritual withFolder(MediaFolder folder) => Ritual(
    id: id,
    title: title,
    daysOfWeek: daysOfWeek,
    timeOfDay: timeOfDay,
    remindersEnabled: remindersEnabled,
    folder: folder,
  );

  Map<String, dynamic> toJson() {
    return {
      "id": id,
      "title": title,
      "daysOfWeek": daysOfWeek,
      "hour": timeOfDay.hour,
      "minute": timeOfDay.minute,
      "remindersEnabled": remindersEnabled,
      "volume": folder.volume,
      "path": folder.path,
    };
  }

  factory Ritual.fromJson(Map<String, dynamic> json) {
    return Ritual(
      id: json["id"] as String,
      title: json["title"] as String? ?? "",
      daysOfWeek: List<bool>.from(
        (json["daysOfWeek"] as List<dynamic>? ?? List<bool>.filled(7, false)),
      ),
      timeOfDay: TimeOfDay(
        hour: (json["hour"] as num?)?.toInt() ?? 9,
        minute: (json["minute"] as num?)?.toInt() ?? 0,
      ),
      remindersEnabled: json["remindersEnabled"] == true,
      folder: MediaFolder.fromMap(json),
    );
  }
}

class RitualsState {
  final List<Ritual> rituals;
  final Map<String, int> streaks;
  final Set<String> completedToday;

  const RitualsState({
    this.rituals = const [],
    this.streaks = const {},
    this.completedToday = const {},
  });
}
