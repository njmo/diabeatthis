import 'package:cloud_firestore/cloud_firestore.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';

/// Reads the current roster and the safe part of an invitation from Firestore.
class FirestoreFamilyStatusReader {
  const FirestoreFamilyStatusReader(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  static const _server = GetOptions(source: Source.server);

  Stream<void> watchDocument(String path) => firestore
      .doc(path)
      .snapshots(includeMetadataChanges: true)
      .where(
        (snapshot) =>
            !snapshot.metadata.isFromCache &&
            !snapshot.metadata.hasPendingWrites,
      )
      .map((_) {});

  Future<Map<String, dynamic>> read({
    String? expectedUid,
    void Function(String path)? observe,
  }) async {
    Future<Map<String, dynamic>?> readDocument(String path) async {
      final document = await firestore.doc(path).get(_server);
      observe?.call(path);
      return document.data();
    }

    final uid = currentUid();
    if (uid == null || (expectedUid != null && expectedUid != uid)) {
      throw StateError('Google account changed');
    }
    final bindingPath = familyMembershipPath(uid);
    final account = await readDocument(bindingPath);
    final familyId = account?['familyId'] as String?;
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> result;
    if (familyId == null) {
      final join = await readDocument('familyJoinRequests/$uid');
      final state = _state(join, now);
      result = {
        'members': <Object>[],
        'joinState': state == 'accepted' ? 'revoked' : state,
        'expiresAt': _activeExpiry(join, state),
      };
    } else {
      final path = 'families/$familyId';
      final family = await readDocument(path);
      if (family == null) throw StateError('Family membership changed');
      final members = (family['memberUids'] as List).cast<String>();
      final managers = (family['managerUids'] as List).cast<String>();
      final child = family['childUid'] == uid && account?['role'] == 'child';
      final manager =
          managers.contains(uid) && account?['role'] == 'managingCaregiver';
      if (!members.contains(uid) || (!child && !manager)) {
        throw StateError('Family membership changed');
      }
      final inviteId = family['activeInviteId'] as String?;
      final invite = await _invitation(inviteId, readDocument);
      final state = _state(invite, now);
      final pending =
          (manager || (child && managers.isEmpty)) &&
              inviteId != null &&
              state == 'pending'
          ? await readDocument('$path/joinApprovals/$inviteId')
          : null;
      final others = members.where((id) => id != uid).toList();
      final profiles = await Future.wait([
        for (final id in others) readDocument('$path/chatProfiles/$id'),
      ]);
      final current = await readDocument(path);
      if (current?['activeInviteId'] != inviteId ||
          !_same(current?['memberUids'], members) ||
          !_same(current?['managerUids'], managers)) {
        throw StateError('Family membership changed');
      }
      result = {
        'familyId': familyId,
        'childUid': family['childUid'],
        'memberUids': members,
        'members': [
          for (var i = 0; i < others.length; i++)
            {
              'id': others[i],
              'displayName': profiles[i]?['displayName'] ?? '',
              'photoUrl': profiles[i]?['photoUrl'],
              'role': others[i] == family['childUid']
                  ? 'child'
                  : 'managingCaregiver',
              'invitationId':
                  state == 'accepted' && invite?['candidateUid'] == others[i]
                  ? inviteId
                  : '',
              'canDisconnect':
                  manager &&
                  (others[i] == family['childUid'] || managers.length > 1),
            },
        ],
        'canLeave': manager,
        'pending': pending,
        'expiresAt': _activeExpiry(invite, state),
        if (child) ...{
          'activeInvitationId': inviteId,
          'activeInvitationRevision': family['invitationRevision'] ?? 0,
          'invitationState': state,
        },
      };
    }
    final confirmed = await readDocument(bindingPath);
    if (currentUid() != uid ||
        confirmed?['familyId'] != familyId ||
        confirmed?['role'] != account?['role']) {
      throw StateError('Family membership changed');
    }
    return result;
  }

  Future<Map<String, dynamic>?> _invitation(
    String? id,
    Future<Map<String, dynamic>?> Function(String) readDocument,
  ) async {
    if (id == null) return null;
    try {
      return await readDocument('familyInvitationStatus/$id');
    } on FirebaseException catch (error) {
      // An invitation from the previous schema can outlive the client update
      // by at most its original short validity window.
      if (error.code == 'permission-denied') return null;
      rethrow;
    }
  }

  static int? _activeExpiry(Map<String, dynamic>? invite, String? state) =>
      state == 'open' || state == 'pending'
      ? (invite?['expiresAt'] as int?)
      : null;

  static String? _state(Map<String, dynamic>? invite, int now) {
    final state = invite?['state'] as String?;
    final expires = invite?['expiresAt'] as int?;
    return (state == 'open' || state == 'pending') &&
            expires != null &&
            expires <= now
        ? 'expired'
        : state;
  }

  static bool _same(Object? value, List<String> expected) =>
      value is List &&
      value.length == expected.length &&
      List.generate(
        expected.length,
        (i) => value[i] == expected[i],
      ).every((same) => same);
}
