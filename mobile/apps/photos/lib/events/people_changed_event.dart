import "package:photos/events/event.dart";
import "package:photos/models/ml/face/person.dart";

class PeopleChangedEvent extends Event {
  final PeopleEventType type;
  final String source;
  final PersonEntity? person;
  final bool mayHavePersonJoins;
  final bool removedCurrentUser;

  PeopleChangedEvent({
    this.type = PeopleEventType.defaultType,
    this.source = "",
    this.person,
    this.mayHavePersonJoins = false,
    this.removedCurrentUser = false,
  });

  bool get mayChangeMembership =>
      type == PeopleEventType.regroupedFaces || mayHavePersonJoins;

  @override
  String get reason => '$runtimeType{type: ${type.name}, "via": $source}';
}

enum PeopleEventType {
  defaultType,
  removedFaceFromCluster,
  saveOrEditPerson,
  addedClusterToPerson,
  regroupedFaces,
}
