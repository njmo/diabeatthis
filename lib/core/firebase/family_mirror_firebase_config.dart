import 'local_family_firebase.dart';

const familyMirrorPublisherEpoch = String.fromEnvironment(
  'FAMILY_MIRROR_PUBLISHER_EPOCH',
);
const familyMirrorCutoverProject = String.fromEnvironment(
  'FAMILY_MIRROR_CUTOVER_PROJECT',
);
bool validFamilyMirrorEpoch(String epoch) =>
    RegExp(r'^[a-f0-9]{32}$').hasMatch(epoch);

final typedFamilyMirrorRequested =
    validFamilyMirrorEpoch(familyMirrorPublisherEpoch) &&
    (localFamilyFirebaseEnabled
        ? familyMirrorCutoverProject == localFamilyFirebaseProject
        : familyMirrorCutoverProject.isNotEmpty &&
              !familyMirrorCutoverProject.startsWith('demo-'));

bool allowsTypedFamilyFirestore({
  required String projectId,
  required String publisherEpoch,
  required String cutoverProject,
  required String? host,
  required bool? sslEnabled,
}) {
  if (!validFamilyMirrorEpoch(publisherEpoch)) return false;
  return cutoverProject.isNotEmpty &&
      !cutoverProject.startsWith('demo-') &&
      projectId == cutoverProject &&
      sslEnabled != false &&
      (host == null || host == 'firestore.googleapis.com');
}

/// The demo project has a separate debug-only transport configuration.
/// The cloud predicate above is unchanged and never accepts a demo project.
bool allowsConfiguredFamilyFirestore({
  required String projectId,
  required String publisherEpoch,
  required String cutoverProject,
  required String? host,
  required bool? sslEnabled,
}) {
  if (localFamilyFirebaseEnabled) {
    return validFamilyMirrorEpoch(publisherEpoch) &&
        cutoverProject == localFamilyFirebaseProject &&
        projectId == localFamilyFirebaseProject &&
        host == '$localFamilyFirebaseHost:$localFamilyFirestorePort' &&
        sslEnabled == false;
  }
  return allowsTypedFamilyFirestore(
    projectId: projectId,
    publisherEpoch: publisherEpoch,
    cutoverProject: cutoverProject,
    host: host,
    sslEnabled: sslEnabled,
  );
}
