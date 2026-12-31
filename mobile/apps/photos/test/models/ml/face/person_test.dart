import "package:flutter_test/flutter_test.dart";
import "package:photos/models/ml/face/person.dart";

void main() {
  group("PersonData.fromJson", () {
    test("treats a null name as an ignored unnamed person", () {
      final person = PersonData.fromJson({
        "name": null,
        "assigned": [
          {
            "id": "cluster-1",
            "faces": ["face-1"],
          },
        ],
      });

      expect(person.name, isEmpty);
      expect(person.isIgnored, isTrue);
      expect(person.assigned, ["cluster-1"]);
      expect(person.toJson()["assigned"], ["cluster-1"]);
      expect(PersonData.fromJson(person.toJson()).assigned, person.assigned);
    });
  });
}
