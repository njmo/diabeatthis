import 'package:cloud_firestore/cloud_firestore.dart';

import 'family_membership_path.dart';

/// Resolves the family from the signed-in member's server-side account.
Future<String> readFamilyEntryScope(
  FirebaseFirestore firestore,
  String memberUid,
) async {
  final account = await firestore
      .doc(familyMembershipPath(memberUid))
      .get(const GetOptions(source: Source.server));
  final familyId = account.data()?['familyId'];
  if (familyId is! String || familyId.isEmpty || familyId.contains('/')) {
    throw StateError('Family membership is unavailable');
  }
  return familyId;
}

CollectionReference<Map<String, dynamic>> familyEntries(
  FirebaseFirestore firestore,
  String familyId,
  String kind,
) => firestore.collection('families/$familyId/entries/data/$kind');

DocumentReference<Map<String, dynamic>> familyPublicationGrant(
  FirebaseFirestore firestore,
  String familyId,
  String sourceId,
) => firestore.doc('families/$familyId/typedMirrorControls/$sourceId');

DocumentReference<Map<String, dynamic>> familyMirrorSource(
  FirebaseFirestore firestore,
  String familyId,
) => firestore.doc('families/$familyId/mirror/source');

Stream<DocumentSnapshot<Map<String, dynamic>>> watchFamilyMirrorSource(
  FirebaseFirestore firestore,
  String uid,
) async* {
  final familyId = await readFamilyEntryScope(firestore, uid);
  yield* familyMirrorSource(
    firestore,
    familyId,
  ).snapshots(includeMetadataChanges: true);
}
