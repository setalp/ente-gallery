import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/viewer/people/merge_clusters_to_person_sheet.dart";
import "package:photos/utils/dialog_util.dart";

Future<ManualPersonAssignmentResult?> addFilesToPerson(
  BuildContext context,
  List<EnteFile> files, {
  SelectionIdentities? identities,
}) async {
  try {
    identities ??= SelectionIdentities.capture(files);
    final persons = await loadMergeablePersons();
    if (!context.mounted) return null;
    if (persons.isEmpty) {
      showShortToast(
        context,
        context.strings.pleaseNamePersonInPeopleSectionFirst,
      );
      return null;
    }
    final result = await showMergeClustersToPersonPage(
      context,
      initialPersons: persons,
    );
    if (result == null) return null;
    await identities?.verify(files);
    final ids = await OfflineFilesDB.instance.ensureLocalIntIds(
      files.map((file) => file.localID!).toSet(),
    );
    final assignment = await PersonService.instance.addManualFileAssignments(
      personID: result.personId,
      fileIDs: ids.values.toSet(),
    );
    if (context.mounted) {
      final name = assignment.person.data.name;
      showShortToast(
        context,
        assignment.addedFileIds.isNotEmpty
            ? context.strings.addedFilesToPerson(
                count: assignment.addedFileIds.length,
                personName: name,
              )
            : context.strings.filesAlreadyLinkedToPerson(
                count: assignment.alreadyAssignedFileIds.length,
                personName: name,
              ),
      );
    }
    return assignment;
  } catch (error) {
    if (context.mounted) {
      await showGenericErrorDialog(context: context, error: error);
    }
    return null;
  }
}
