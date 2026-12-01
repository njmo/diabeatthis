import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/data_sources/firestore/firestore_typed_family_mirror_transport.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/firebase/family_mirror_firebase_config.dart';
import 'firestore_caregiver_domain_writes.dart';
import 'typed_caregiver_operation_receiver.dart';
import 'typed_family_mirror_dispatcher.dart';
import 'typed_family_mirror_publisher.dart';

enum RemoteDatabaseBackend { firestore }

typedef RemoteDatabaseConfig = ({
  RemoteDatabaseBackend backend,
  String publisherEpoch,
});

final remoteDatabaseConfigProvider = Provider<RemoteDatabaseConfig>(
  (ref) => (
    backend: RemoteDatabaseBackend.firestore,
    publisherEpoch: familyMirrorPublisherEpoch,
  ),
);

final remoteDatabaseProvider =
    Provider.family<FirestoreRemoteDatabase?, RemoteDatabaseConfig>((
      ref,
      config,
    ) {
      switch (config.backend) {
        case RemoteDatabaseBackend.firestore:
          final firestore = ref.watch(firestoreProvider);
          return firestore == null
              ? null
              : FirestoreRemoteDatabase(firestore, config.publisherEpoch);
      }
    });

class FirestoreRemoteDatabase {
  FirestoreRemoteDatabase(this.firestore, this.publisherEpoch);

  final FirebaseFirestore firestore;
  final String publisherEpoch;

  String? currentUid() =>
      FirebaseAuth.instanceFor(app: firestore.app).currentUser?.uid;

  Stream<({bool fromCache, Map<String, dynamic>? data})> watchPlanningSignal(
    FamilyPlanningSignal signal,
    String uid,
  ) => watchFamilyMirrorSource(firestore, uid)
      .where((_) => currentUid() == uid)
      .map(
        (event) => (fromCache: event.metadata.isFromCache, data: event.data()),
      );

  FirestoreCaregiverDomainWrites get caregiverWrites =>
      FirestoreCaregiverDomainWrites(firestore, currentUid);

  CaregiverDomainOperationInbox get caregiverInbox =>
      FirestoreCaregiverOperationInbox(caregiverWrites);

  bool get canPublish {
    final settings = firestore.settings;
    return allowsTypedFamilyFirestore(
      projectId: firestore.app.options.projectId,
      publisherEpoch: publisherEpoch,
      cutoverProject: familyMirrorCutoverProject,
      host: settings.host,
      sslEnabled: settings.sslEnabled,
    );
  }

  Future<bool> activateTypedMirror(
    TypedFamilyMirrorStore store, {
    required String uid,
    required bool Function() stillEligible,
  }) async {
    if (!canPublish || currentUid() != uid || !stillEligible()) return false;
    final scope = await store.readScope(uid);
    if (scope == null) return false;
    try {
      final familyId = await readFamilyEntryScope(firestore, uid);
      final reference = familyPublicationGrant(
        firestore,
        familyId,
        scope.sourceId,
      );
      final grant = (await reference.get(
        const GetOptions(source: Source.server),
      )).data();
      if (grant?['enabled'] != true ||
          grant?['consentRevision'] != scope.consentRevision ||
          grant?['publisherEpoch'] != publisherEpoch) {
        return false;
      }
    } on FirebaseException {
      return false;
    }
    return store.activateTransport(
      scope,
      isCurrentAccount: () => currentUid() == uid && stillEligible(),
    );
  }

  Future<String?> reconcileGrant({
    required TypedFamilyMirrorScope scope,
    required bool enabled,
    required Future<bool> Function() permitted,
  }) async {
    if (!canPublish) return null;
    return firestore.runTransaction((transaction) async {
      if (currentUid() != scope.ownerUid || !await permitted()) return null;
      final account = await transaction.get(
        firestore.doc(familyMembershipPath(scope.ownerUid)),
      );
      final familyId = account.data()?['familyId'];
      if (familyId is! String) return null;
      final source = familyMirrorSource(firestore, familyId);
      final currentSource = (await transaction.get(source)).data();
      if (currentSource != null &&
          (currentSource['ownerUid'] != scope.ownerUid ||
              currentSource['sourceId'] != scope.sourceId)) {
        return null;
      }
      final grant = familyPublicationGrant(firestore, familyId, scope.sourceId);
      final data = (await transaction.get(grant)).data();
      final revision = data?['consentRevision'];
      if (currentUid() != scope.ownerUid ||
          !await permitted() ||
          currentUid() != scope.ownerUid) {
        return null;
      }
      if (currentSource == null && data == null && enabled) {
        transaction.set(source, {
          'ownerUid': scope.ownerUid,
          'sourceId': scope.sourceId,
          'sequence': 0,
        });
        transaction.set(grant, {
          'sourceId': scope.sourceId,
          'consentRevision': scope.consentRevision,
          'publisherEpoch': publisherEpoch,
          'enabled': true,
        });
        return familyId;
      }
      if (currentSource == null) return null;
      if (revision is! int || revision > scope.consentRevision) return null;
      if (enabled && data?['publisherEpoch'] != publisherEpoch) return null;
      if (revision == scope.consentRevision) {
        return data?['enabled'] == enabled ? familyId : null;
      }
      transaction.update(grant, {
        'enabled': enabled,
        'consentRevision': scope.consentRevision,
      });
      return familyId;
    });
  }

  TypedFamilyMirrorUiPublisher createPublisher(TypedFamilyMirrorStore store) {
    if (!canPublish) throw StateError('Family publication is unavailable');
    final transport = FirestoreTypedFamilyMirrorTransport(
      firestore,
      currentUid: currentUid,
      publisherEpoch: publisherEpoch,
    );
    return TypedFamilyMirrorPublisher(store: store, publish: transport.publish);
  }
}

enum FamilyPlanningSignal { mirror }
