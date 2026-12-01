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
    familyMirrorCutoverProject.isNotEmpty &&
    !familyMirrorCutoverProject.startsWith('demo-');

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
