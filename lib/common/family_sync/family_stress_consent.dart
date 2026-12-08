import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import 'remote_database_provider.dart';

final familyStressConsentProvider = Provider<FamilyStressConsent?>((ref) {
  final remote = ref.watch(
    remoteDatabaseProvider(ref.watch(remoteDatabaseConfigProvider)),
  );
  if (remote == null) return null;
  return FamilyStressConsent(
    remote.firestore,
    remote.currentUid,
    TypedFamilyMirrorStore(ref.watch(databaseProvider)),
  );
});

class FamilyStressConsent {
  const FamilyStressConsent(this.firestore, this.currentUid, this.store);
  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  final TypedFamilyMirrorStore store;
  static const _server = GetOptions(source: Source.server);

  void _confirmed(DocumentSnapshot snapshot) {
    if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
      throw StateError('Family data is not confirmed');
    }
  }

  Future<({String familyId, String sourceId, String ownerUid, bool enabled})?>
  read(String uid) async {
    if (currentUid() != uid) throw StateError('Account changed');
    final member = await firestore.doc(familyMembershipPath(uid)).get(_server);
    _confirmed(member);
    final family = member.data()?['familyId'];
    if (family is! String || family.isEmpty || family.contains('/'))
      return null;
    final source = await familyMirrorSource(firestore, family).get(_server);
    _confirmed(source);
    final sourceId = source.data()?['sourceId'];
    final owner = source.data()?['ownerUid'];
    if (sourceId is! String || owner is! String) return null;
    final grant = await familyPublicationGrant(
      firestore,
      family,
      sourceId,
    ).get(_server);
    _confirmed(grant);
    final consent = await firestore
        .doc('families/$family/mirror/stressConsent')
        .get(_server);
    _confirmed(consent);
    if (currentUid() != uid) throw StateError('Account changed');
    return (
      familyId: family,
      sourceId: sourceId,
      ownerUid: owner,
      enabled:
          consent.data()?['ownerUid'] == owner &&
          consent.data()?['sourceId'] == sourceId &&
          consent.data()?['consentRevision'] ==
              grant.data()?['consentRevision'] &&
          consent.data()?['enabled'] == true,
    );
  }

  Future<void> write(
    String uid, {
    required String familyId,
    required String sourceId,
    required bool enabled,
  }) async {
    if (currentUid() != uid) throw StateError('Account changed');
    final local = await store.readScope(uid);
    if (local == null ||
        local.familyId != familyId ||
        local.sourceId != sourceId ||
        (await store.readConflictState(uid)).state != null)
      throw StateError('Device is not active');
    await firestore.runTransaction((transaction) async {
      final member = await transaction.get(
        firestore.doc(familyMembershipPath(uid)),
      );
      final source = await transaction.get(
        familyMirrorSource(firestore, familyId),
      );
      final grant = await transaction.get(
        familyPublicationGrant(firestore, familyId, sourceId),
      );
      _confirmed(member);
      _confirmed(source);
      _confirmed(grant);
      final remote = grant.data();
      final latest = await store.readScope(uid);
      if (currentUid() != uid ||
          member.data()?['role'] != 'child' ||
          member.data()?['familyId'] != familyId ||
          source.data()?['ownerUid'] != uid ||
          source.data()?['sourceId'] != sourceId ||
          remote?['sourceId'] != sourceId ||
          remote?['enabled'] != true ||
          (remote?['phase'] ?? 'active') != 'active' ||
          remote?['consentRevision'] != local.consentRevision ||
          (remote!.containsKey('deviceLease') &&
              remote['deviceLease'] != local.deviceLease) ||
          latest?.sourceId != local.sourceId ||
          latest?.deviceLease != local.deviceLease ||
          (await store.readConflictState(uid)).state != null)
        throw StateError('Family scope changed');
      transaction
          .set(firestore.doc('families/$familyId/mirror/stressConsent'), {
            'ownerUid': uid,
            'sourceId': sourceId,
            'enabled': enabled,
            'consentRevision': local.consentRevision,
            'deviceLease': remote['deviceLease'],
          });
    });
    if (currentUid() != uid) throw StateError('Account changed');
  }
}
