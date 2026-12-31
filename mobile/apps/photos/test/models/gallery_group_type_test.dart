import "package:flutter_test/flutter_test.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/viewer/gallery/component/group/type.dart";

void main() {
  test("groups use the photo's calendar day across midnight", () {
    final midnight = DateTime.utc(2026).microsecondsSinceEpoch;
    final file = _fileAt(DateTime(2026, 1, 1, 1))..localDateTime = midnight - 1;
    expect(GroupType.day.getGroupRange(file), (
      DateTime.utc(2025, 12, 31).microsecondsSinceEpoch,
      midnight - 1,
    ));
    expect(GroupType.year.getGroupRange(file), (
      DateTime.utc(2025).microsecondsSinceEpoch,
      midnight - 1,
    ));
  });

  group("week group range", () {
    test("includes Monday through the final microsecond of Sunday", () {
      final nextMonday = DateTime(2026, 8, 24);
      final sundayFinalMicrosecond = nextMonday.subtract(
        const Duration(microseconds: 1),
      );

      final range = GroupType.week.getGroupRange(
        _fileAt(sundayFinalMicrosecond),
      );

      expect(range, (
        DateTime.utc(2026, 8, 17).microsecondsSinceEpoch,
        DateTime.utc(2026, 8, 24).microsecondsSinceEpoch - 1,
      ));
    });
  });
}

EnteFile _fileAt(DateTime date) {
  return EnteFile()..creationTime = date.microsecondsSinceEpoch;
}
