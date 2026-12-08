import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import '../../../core/data_sources/firestore/family_membership_path.dart';

/// Server-only admission, independent of chat or medical workflow settings.
Future<({String familyId, String epoch, String role})?> readGlanceMembership(
  FirebaseFirestore firestore,
  String uid,
) async {
  const server = GetOptions(source: Source.server);
  final account = (await firestore.doc(familyMembershipPath(uid)).get(server))
      .data();
  final familyId = account?['familyId'];
  final role = account?['role'];
  if (familyId is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(familyId) ||
      (role != 'child' && role != 'managingCaregiver')) {
    return null;
  }
  final family = (await firestore.doc('families/$familyId').get(server)).data();
  final member =
      (await firestore.doc('families/$familyId/members/$uid').get(server))
          .data();
  final members = family?['memberUids'];
  final managers = family?['managerUids'];
  if (member?['role'] != role ||
      members is! List ||
      !members.contains(uid) ||
      (role == 'child'
          ? (family?['childUid'] != uid)
          : (managers is! List || !managers.contains(uid)))) {
    return null;
  }
  final epoch = sha256
      .convert(
        utf8.encode(
          jsonEncode([member?['invitationId'] ?? '', member?['joinedAt'] ?? 0]),
        ),
      )
      .toString();
  return (familyId: familyId, epoch: epoch, role: role as String);
}

Future<bool> glucoseSharingAllowed(
  FirebaseFirestore firestore,
  String familyId,
) async =>
    (await firestore
            .doc('families/$familyId/glucoseConsent/current')
            .get(const GetOptions(source: Source.server)))
        .data()?['enabled'] ==
    true;
