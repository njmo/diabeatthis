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
import '../privacy/data_consent.dart';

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

/// The server confirmed that the pending reset can no longer be continued.
class CloudResetNeedsConfirmation extends StateError {
  CloudResetNeedsConfirmation() : super('Cloud reset needs fresh confirmation');
}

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
    return allowsConfiguredFamilyFirestore(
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
          grant?['phase'] == 'transferring' ||
          grant?['consentRevision'] != scope.consentRevision ||
          grant?['publisherEpoch'] != publisherEpoch ||
          (grant?['deviceLease'] is String &&
              grant?['deviceLease'] != scope.deviceLease)) {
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
    final outcome = await reconcileGrantOutcome(
      scope: scope,
      enabled: enabled,
      permitted: permitted,
    );
    return outcome.status == ReconcileGrantStatus.reconciled
        ? outcome.familyId
        : null;
  }

  Future<ReconcileGrantOutcome> reconcileGrantOutcome({
    required TypedFamilyMirrorScope scope,
    required bool enabled,
    required Future<bool> Function() permitted,
  }) async {
    if (!canPublish) return const ReconcileGrantOutcome.unavailable();
    return firestore.runTransaction((transaction) async {
      if (currentUid() != scope.ownerUid || !await permitted()) {
        return const ReconcileGrantOutcome.unavailable();
      }
      final account = await transaction.get(
        firestore.doc(familyMembershipPath(scope.ownerUid)),
      );
      final familyId = account.data()?['familyId'];
      if (familyId is! String) return const ReconcileGrantOutcome.unavailable();
      final source = familyMirrorSource(firestore, familyId);
      final currentSource = (await transaction.get(source)).data();
      if (currentSource != null &&
          currentSource['ownerUid'] == scope.ownerUid &&
          currentSource['sourceId'] is String &&
          currentSource['sourceId'] != scope.sourceId) {
        return ReconcileGrantOutcome.foreignSource(
          familyId: familyId,
          remoteSourceId: currentSource['sourceId'] as String,
        );
      }
      if (currentSource != null &&
          (currentSource['ownerUid'] != scope.ownerUid ||
              currentSource['sourceId'] != scope.sourceId)) {
        return const ReconcileGrantOutcome.unavailable();
      }
      final grant = familyPublicationGrant(firestore, familyId, scope.sourceId);
      final data = (await transaction.get(grant)).data();
      if (data != null &&
          data['deviceLease'] is String &&
          (scope.deviceLease == null ||
              data['deviceLease'] != scope.deviceLease)) {
        return ReconcileGrantOutcome.superseded(familyId);
      }
      if (data?['phase'] == 'transferring') {
        return const ReconcileGrantOutcome.unavailable();
      }
      final revision = data?['consentRevision'];
      if (currentUid() != scope.ownerUid ||
          !await permitted() ||
          currentUid() != scope.ownerUid) {
        return const ReconcileGrantOutcome.unavailable();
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
          if (scope.deviceLease != null) ...{
            'deviceLease': scope.deviceLease,
            'leaseCounter': 1,
          },
        });
        return ReconcileGrantOutcome.reconciled(familyId);
      }
      if (currentSource == null) {
        return const ReconcileGrantOutcome.unavailable();
      }
      if (revision is! int || revision > scope.consentRevision) {
        return const ReconcileGrantOutcome.unavailable();
      }
      if (enabled && data?['publisherEpoch'] != publisherEpoch) {
        return const ReconcileGrantOutcome.unavailable();
      }
      // Adopt the lease independently of sharing consent. Chat and other
      // account services must not become unavailable when publication is off.
      // A revision bump reflects an explicit local consent change; equal
      // revisions must preserve the existing consent.
      if (scope.deviceLease != null &&
          data?['deviceLease'] == null &&
          data?['publisherEpoch'] == publisherEpoch &&
          (revision < scope.consentRevision ||
              revision == scope.consentRevision &&
                  data?['enabled'] == enabled)) {
        final assignment = (data?['executorAssignment'] as int? ?? 0) + 1;
        transaction.update(grant, {
          'deviceLease': scope.deviceLease,
          'leaseCounter': 1,
          'executorAssignment': assignment,
          'enabled': enabled,
          'consentRevision': scope.consentRevision,
        });
        return ReconcileGrantOutcome.reconciled(
          familyId,
          executorAssignment: assignment,
        );
      }
      if (revision == scope.consentRevision) {
        return data?['enabled'] == enabled
            ? ReconcileGrantOutcome.reconciled(
                familyId,
                executorAssignment: data?['executorAssignment'] as int?,
              )
            : const ReconcileGrantOutcome.unavailable();
      }
      transaction.update(grant, {
        'enabled': enabled,
        'consentRevision': scope.consentRevision,
        if (data?['deviceLease'] is String)
          'leaseCounter': (data?['leaseCounter'] as int? ?? 0) + 1,
      });
      return ReconcileGrantOutcome.reconciled(familyId);
    });
  }

  Future<({String familyId, int consentRevision, int executorAssignment})>
  takeoverSource({
    required String ownerUid,
    required String sourceId,
    required String newDeviceLease,
    required Future<bool> Function() permitted,
    int? expectedConsentRevision,
    bool? expectedGrantEnabled,
    String? expectedFamilyId,
    bool checkPreviousGrant = false,
    String? expectedPreviousDeviceLease,
    int? expectedPreviousLeaseCounter,
    String? expectedPreviousPhase,
    int? expectedSourceSequence,
  }) async {
    if (!canPublish) {
      throw StateError('Family publication is unavailable');
    }
    return firestore.runTransaction((transaction) async {
      if (currentUid() != ownerUid || !await permitted()) {
        throw StateError('Takeover not permitted');
      }
      final account = await transaction.get(
        firestore.doc(familyMembershipPath(ownerUid)),
      );
      final familyId = account.data()?['familyId'];
      if (familyId is! String ||
          (expectedFamilyId != null && familyId != expectedFamilyId)) {
        throw StateError('Family membership missing');
      }
      final source = (await transaction.get(
        familyMirrorSource(firestore, familyId),
      )).data();
      if (source == null ||
          source['ownerUid'] != ownerUid ||
          source['sourceId'] != sourceId ||
          ((checkPreviousGrant || expectedSourceSequence != null) &&
              source['sequence'] != expectedSourceSequence)) {
        throw StateError('Mirror source mismatch');
      }
      final grantRef = familyPublicationGrant(firestore, familyId, sourceId);
      final grant = (await transaction.get(grantRef)).data();
      if (grant == null || grant['publisherEpoch'] != publisherEpoch) {
        throw StateError('Publication grant unavailable');
      }
      if (checkPreviousGrant &&
          (grant['deviceLease'] != expectedPreviousDeviceLease ||
              grant['leaseCounter'] != expectedPreviousLeaseCounter ||
              grant['phase'] != expectedPreviousPhase)) {
        throw StateError('Publication grant changed during restore');
      }
      if ((expectedConsentRevision != null &&
              grant['consentRevision'] != expectedConsentRevision) ||
          (expectedGrantEnabled != null &&
              grant['enabled'] != expectedGrantEnabled)) {
        throw StateError('Publication consent changed during restore');
      }
      if (currentUid() != ownerUid ||
          !await permitted() ||
          currentUid() != ownerUid) {
        throw StateError('Child account changed during restore');
      }
      // A transfer changes device ownership, never sharing consent.
      final nextConsent = grant['consentRevision'] as int;
      final nextExecutor = (grant['executorAssignment'] as int? ?? 0) + 1;
      final nextLeaseCounter = grant.containsKey('deviceLease')
          ? (grant['leaseCounter'] as int) + 1
          : 1;
      final previousLease = grant['deviceLease'] as String?;
      final retiredLeases = List<String>.from(
        grant['retiredDeviceLeases'] as List? ?? const [],
      );
      if (newDeviceLease == previousLease ||
          retiredLeases.contains(newDeviceLease)) {
        throw StateError('The new device lease must be fresh');
      }
      transaction.update(grantRef, {
        'deviceLease': newDeviceLease,
        'leaseCounter': nextLeaseCounter,
        'executorAssignment': nextExecutor,
        if (previousLease != null)
          'retiredDeviceLeases': [...retiredLeases, previousLease],
        'phase': 'transferring',
      });
      return (
        familyId: familyId,
        consentRevision: nextConsent,
        executorAssignment: nextExecutor,
      );
    });
  }

  /// Replaces the remote pointer and creates its grant in one server commit.
  /// A repeated call with the same replacement identity only verifies the
  /// existing commit, never rotates a second time.
  Future<({String familyId, int consentRevision, bool enabled})> resetSource({
    required String ownerUid,
    required String expectedSourceId,
    required String replacementSourceId,
    required String deviceLease,
    required Future<bool> Function() permitted,
    bool allowRotation = true,
  }) async {
    final hex = RegExp(r'^[a-f0-9]{32}$');
    if (!canPublish ||
        !hex.hasMatch(expectedSourceId) ||
        !hex.hasMatch(replacementSourceId) ||
        !hex.hasMatch(deviceLease) ||
        expectedSourceId == replacementSourceId) {
      throw StateError('Invalid cloud reset identity');
    }
    return firestore.runTransaction((transaction) async {
      Future<void> requireAccount() async {
        if (currentUid() != ownerUid ||
            !await permitted() ||
            currentUid() != ownerUid) {
          throw StateError('Child account changed during cloud reset');
        }
      }

      Future<Map<String, dynamic>?> readConfirmed(
        DocumentReference<Map<String, dynamic>> reference,
      ) async {
        final snapshot = await transaction.get(reference);
        if (snapshot.metadata.isFromCache ||
            snapshot.metadata.hasPendingWrites) {
          throw StateError('Cloud reset state is not confirmed');
        }
        await requireAccount();
        return snapshot.data();
      }

      await requireAccount();
      final account = await readConfirmed(
        firestore.doc(familyMembershipPath(ownerUid)),
      );
      if (account == null ||
          account['role'] == 'caregiver' ||
          account['role'] == 'managingCaregiver') {
        throw CloudResetNeedsConfirmation();
      }
      final familyId = account['familyId'];
      if (account['role'] != 'child' ||
          familyId is! String ||
          familyId.isEmpty ||
          familyId.contains('/')) {
        throw StateError('Child family membership missing');
      }
      final sourceRef = familyMirrorSource(firestore, familyId);
      final source = await readConfirmed(sourceRef);
      final sourceId = source?['sourceId'];
      if (source == null) throw CloudResetNeedsConfirmation();
      if (source['ownerUid'] != ownerUid ||
          sourceId is! String ||
          !hex.hasMatch(sourceId)) {
        throw StateError('Cloud source unavailable');
      }
      if (sourceId != expectedSourceId && sourceId != replacementSourceId) {
        throw CloudResetNeedsConfirmation();
      }
      final grant = await readConfirmed(
        familyPublicationGrant(firestore, familyId, sourceId),
      );
      final revision = grant?['consentRevision'];
      final enabled = grant?['enabled'];
      if (grant?['publisherEpoch'] != publisherEpoch ||
          revision is! int ||
          revision < 1 ||
          enabled is! bool) {
        throw StateError('Publication grant unavailable');
      }
      await requireAccount();
      if (sourceId == replacementSourceId) {
        if (grant?['deviceLease'] != deviceLease ||
            grant?['previousSourceId'] != expectedSourceId ||
            grant?['phase'] == 'transferring') {
          throw CloudResetNeedsConfirmation();
        }
      } else {
        if (!allowRotation || grant?['phase'] == 'transferring')
          throw CloudResetNeedsConfirmation();
        transaction.set(sourceRef, {
          'ownerUid': ownerUid,
          'sourceId': replacementSourceId,
          'sequence': 0,
        });
        transaction.set(
          familyPublicationGrant(firestore, familyId, replacementSourceId),
          {
            'sourceId': replacementSourceId,
            'previousSourceId': expectedSourceId,
            'enabled': enabled,
            'consentRevision': revision,
            'publisherEpoch': publisherEpoch,
            'deviceLease': deviceLease,
            'leaseCounter': 1,
          },
        );
      }
      return (familyId: familyId, consentRevision: revision, enabled: enabled);
    });
  }

  Future<void> finishCloudRestore({
    required String ownerUid,
    required String familyId,
    required String sourceId,
    required String deviceLease,
    required Future<bool> Function() permitted,
  }) async {
    if (!canPublish) throw StateError('Family publication is unavailable');
    await firestore.runTransaction<void>((transaction) async {
      if (currentUid() != ownerUid || !await permitted()) {
        throw StateError('Restore account changed');
      }
      final account = (await transaction.get(
        firestore.doc(familyMembershipPath(ownerUid)),
      )).data();
      final source = (await transaction.get(
        familyMirrorSource(firestore, familyId),
      )).data();
      final reference = familyPublicationGrant(firestore, familyId, sourceId);
      final grant = (await transaction.get(reference)).data();
      if (account?['familyId'] != familyId ||
          account?['role'] != 'child' ||
          source?['ownerUid'] != ownerUid ||
          source?['sourceId'] != sourceId ||
          grant?['deviceLease'] != deviceLease ||
          grant?['phase'] != 'transferring') {
        throw StateError('Restore no longer owns the active transfer');
      }
      if (currentUid() != ownerUid ||
          !await permitted() ||
          currentUid() != ownerUid) {
        throw StateError('Restore account changed');
      }
      transaction.update(reference, {
        'phase': 'active',
        'leaseCounter': (grant!['leaseCounter'] as int) + 1,
      });
    });
  }

  TypedFamilyMirrorUiPublisher createPublisher(TypedFamilyMirrorStore store) {
    if (!canPublish) throw StateError('Family publication is unavailable');
    final transport = FirestoreTypedFamilyMirrorTransport(
      firestore,
      currentUid: currentUid,
      publisherEpoch: publisherEpoch,
    );
    return TypedFamilyMirrorPublisher(
      store: store,
      publish: transport.publish,
      publishBatch: transport.publishBatch,
      ownerConsented: (uid) => DataConsentStore.instance.has(
        DataConsentScope.family,
        subject: uid,
        fresh: true,
      ),
    );
  }
}

enum FamilyPlanningSignal { mirror }

enum ReconcileGrantStatus { reconciled, foreignSource, superseded, unavailable }

class ReconcileGrantOutcome {
  const ReconcileGrantOutcome._({
    required this.status,
    this.familyId,
    this.remoteSourceId,
    this.executorAssignment,
  });
  const ReconcileGrantOutcome.reconciled(
    String familyId, {
    int? executorAssignment,
  }) : this._(
         status: ReconcileGrantStatus.reconciled,
         familyId: familyId,
         executorAssignment: executorAssignment,
       );
  const ReconcileGrantOutcome.foreignSource({
    required String familyId,
    required String remoteSourceId,
  }) : this._(
         status: ReconcileGrantStatus.foreignSource,
         familyId: familyId,
         remoteSourceId: remoteSourceId,
       );
  const ReconcileGrantOutcome.superseded(String familyId)
    : this._(status: ReconcileGrantStatus.superseded, familyId: familyId);
  const ReconcileGrantOutcome.unavailable()
    : this._(status: ReconcileGrantStatus.unavailable);

  final ReconcileGrantStatus status;
  final String? familyId;
  final String? remoteSourceId;
  final int? executorAssignment;
}
