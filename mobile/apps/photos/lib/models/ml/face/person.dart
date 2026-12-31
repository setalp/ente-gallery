class PersonEntity {
  final String remoteID;
  final PersonData data;
  PersonEntity(this.remoteID, this.data);
}

// Persist a split's destination so a retry uses the same cluster. A null
// source resets the person, a source without a destination rejects a group or face.
typedef PendingPersonEdit = ({
  String? source,
  String? faceID,
  String? destination,
});

class PersonData {
  static const unchanged = Object();

  final String name;

  // Use isIgnored; it also handles legacy hidden names.
  final bool isHidden;
  final bool isPinned;
  final bool hideFromMemories;

  String? avatarFaceID;
  List<String> assigned;
  List<String> rejectedFaceIDs;
  List<int> manuallyAssigned;

  PendingPersonEdit? pendingEdit;

  // Formatted as yyyy-MM-dd.
  final String? birthDate;

  final bool isMe;

  bool get canShowInMemories => !isIgnored && !hideFromMemories;

  bool get isIgnored =>
      (isHidden || name.isEmpty || name == '(hidden)' || name == '(ignored)');

  PersonData({
    required this.name,
    List<String>? assigned,
    List<String>? rejectedFaceIDs,
    List<int>? manuallyAssigned,
    this.avatarFaceID,
    this.pendingEdit,
    this.isHidden = false,
    this.isPinned = false,
    this.hideFromMemories = false,
    this.birthDate,
    this.isMe = false,
  }) : assigned = assigned ?? <String>[],
       rejectedFaceIDs = rejectedFaceIDs ?? <String>[],
       manuallyAssigned = manuallyAssigned ?? <int>[];
  PersonData copyWith({
    String? name,
    List<String>? assigned,
    String? avatarFaceId,
    bool? isHidden,
    bool? isPinned,
    bool? hideFromMemories,
    Object? birthDate = unchanged,
    bool? isMe,
    List<int>? manuallyAssigned,
  }) {
    return PersonData(
      name: name ?? this.name,
      assigned: assigned ?? this.assigned,
      avatarFaceID: avatarFaceId ?? avatarFaceID,
      pendingEdit: pendingEdit,
      isHidden: isHidden ?? this.isHidden,
      isPinned: isPinned ?? this.isPinned,
      hideFromMemories: hideFromMemories ?? this.hideFromMemories,
      birthDate: identical(birthDate, unchanged)
          ? this.birthDate
          : birthDate as String?,
      isMe: isMe ?? this.isMe,
      rejectedFaceIDs: List.of(rejectedFaceIDs),
      manuallyAssigned:
          manuallyAssigned ?? List<int>.from(this.manuallyAssigned),
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'assigned': assigned,
    'rejectedFaceIDs': rejectedFaceIDs,
    if (pendingEdit case final pending?)
      'pendingEdit': [pending.source, pending.faceID, pending.destination],
    'avatarFaceID': avatarFaceID,
    'isHidden': isHidden,
    'isPinned': isPinned,
    'hideFromMemories': hideFromMemories,
    'birthDate': birthDate,
    'isMe': isMe,
    'manuallyAssigned': manuallyAssigned,
  };

  factory PersonData.fromJson(Map<String, dynamic> json) {
    // Older rows also stored a copy of the faces belonging to each cluster.
    final assigned = <String>[
      for (final group in json['assigned'] ?? const [])
        if (group is String)
          group
        else if (group case {'id': final String id})
          id,
    ];
    final manualAssignmentData = json['manuallyAssigned'];
    final manuallyAssigned = manualAssignmentData is Iterable
        ? List<int>.from(
            manualAssignmentData.map<int?>((value) {
              if (value is num) return value.toInt();
              return int.tryParse(value.toString());
            }).whereType<int>(),
          )
        : <int>[];
    return PersonData(
      name: (json['name'] as String?) ?? '',
      assigned: assigned,
      rejectedFaceIDs: List<String>.from(json['rejectedFaceIDs'] ?? const []),
      pendingEdit: switch (json['pendingEdit'] ?? json['pendingRemoval']) {
        [
          final String? source,
          final String? faceID,
          final String? destination,
        ] =>
          (source: source, faceID: faceID, destination: destination),
        [final String source, final String? faceID] => (
          source: source,
          faceID: faceID,
          destination: null,
        ),
        _ => null,
      },
      manuallyAssigned: manuallyAssigned,
      avatarFaceID: json['avatarFaceID'] as String?,
      isHidden: json['isHidden'] as bool? ?? false,
      isPinned: json['isPinned'] as bool? ?? false,
      hideFromMemories: json['hideFromMemories'] as bool? ?? false,
      birthDate: json['birthDate'] as String?,
      isMe: json['isMe'] as bool? ?? false,
    );
  }
}
