import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_lifecycle_state_provider.dart';
import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import 'family_scope_watch_hub.dart';

typedef FamilyDeviceAdmission = Future<bool> Function(String uid);

enum FamilyDeviceAdmissionState { admitted, denied, unavailable }

typedef FamilyDeviceAdmissionCheck =
    Future<FamilyDeviceAdmissionState> Function(String uid);

bool _confirmed(DocumentSnapshot snapshot) =>
    !snapshot.metadata.isFromCache && !snapshot.metadata.hasPendingWrites;

/// Remote-operation admission only. Local monitoring, history and committed
/// local actions never depend on this network check.
class ActiveChildDeviceGuard {
  const ActiveChildDeviceGuard(this.firestore, this.store, this.currentUid);

  final FirebaseFirestore firestore;
  final TypedFamilyMirrorStore store;
  final String? Function() currentUid;

  // FCM/background runtimes must not wait indefinitely for an offline
  // Firestore server. Timeout is uncertainty, never authorization.
  static const _serverTimeout = Duration(seconds: 4);

  Future<bool> allows(String uid) async =>
      await check(uid) == FamilyDeviceAdmissionState.admitted;

  Future<FamilyDeviceAdmissionState> check(String uid) async {
    const denied = FamilyDeviceAdmissionState.denied;
    const unavailable = FamilyDeviceAdmissionState.unavailable;
    const admitted = FamilyDeviceAdmissionState.admitted;
    if (uid.isEmpty || currentUid() != uid) return denied;
    const server = GetOptions(source: Source.server);
    try {
      final member = await firestore
          .doc(familyMembershipPath(uid))
          .get(server)
          .timeout(_serverTimeout);
      if (currentUid() != uid) return denied;
      if (!_confirmed(member)) return unavailable;
      final binding = member.data();
      final role = binding?['role'];
      final family = binding?['familyId'];
      if (family is! String || family.isEmpty || family.contains('/'))
        return denied;
      if (role == 'managingCaregiver' || role == 'caregiver') return admitted;
      if (role != 'child') return denied;
      final identity = await store.readScope(uid, includeDisabled: true);
      if ((await store.readConflictState(uid)).state != null ||
          await store.hasPendingCloudTransfer(uid) ||
          await store.hasPendingCloudReset(uid) ||
          currentUid() != uid)
        return denied;
      final source = await familyMirrorSource(
        firestore,
        family,
      ).get(server).timeout(_serverTimeout);
      if (currentUid() != uid) return denied;
      if (!_confirmed(source)) return unavailable;
      // A legacy account without a source has not assigned a device yet.
      if (!source.exists) {
        final latest = await store.readScope(uid, includeDisabled: true);
        return currentUid() == uid &&
                latest?.sourceId == identity?.sourceId &&
                latest?.deviceLease == identity?.deviceLease &&
                (await store.readConflictState(uid)).state == null &&
                !await store.hasPendingCloudTransfer(uid) &&
                !await store.hasPendingCloudReset(uid) &&
                currentUid() == uid
            ? admitted
            : denied;
      }
      final sourceData = source.data();
      final sourceId = sourceData?['sourceId'];
      if (identity == null ||
          sourceId != identity.sourceId ||
          sourceData?['ownerUid'] != uid)
        return denied;
      final grant = await familyPublicationGrant(
        firestore,
        family,
        identity.sourceId,
      ).get(server).timeout(_serverTimeout);
      if (currentUid() != uid) return denied;
      if (!_confirmed(grant)) return unavailable;
      if (!grant.exists) return denied;
      final value = grant.data();
      if (value == null ||
          value['sourceId'] != identity.sourceId ||
          (value['phase'] ?? 'active') != 'active' ||
          (value['deviceLease'] != null &&
              value['deviceLease'] != identity.deviceLease))
        return denied;
      // A device with a local lease must wait for the server-side legacy
      // grant adoption. An absent server lease is uncertainty, not approval.
      if (value['deviceLease'] == null && identity.deviceLease != null) {
        return unavailable;
      }
      final latest = await store.readScope(uid, includeDisabled: true);
      return currentUid() == uid &&
              latest?.sourceId == identity.sourceId &&
              latest?.deviceLease == identity.deviceLease &&
              (await store.readConflictState(uid)).state == null &&
              !await store.hasPendingCloudTransfer(uid) &&
              !await store.hasPendingCloudReset(uid) &&
              currentUid() == uid
          ? admitted
          : denied;
    } on FirebaseException catch (error) {
      return currentUid() != uid ||
              error.code == 'permission-denied' ||
              error.code == 'unauthenticated'
          ? denied
          : unavailable;
    } catch (_) {
      return currentUid() != uid ? denied : unavailable;
    }
  }
}

final familyDeviceAdmissionStatusProvider = Provider<FamilyDeviceAdmissionCheck>(
  (ref) {
    final firestore = ref.watch(firestoreProvider);
    if (firestore == null)
      return (_) async => FamilyDeviceAdmissionState.unavailable;
    final guard = ActiveChildDeviceGuard(
      firestore,
      TypedFamilyMirrorStore(ref.watch(databaseProvider)),
      () => FirebaseAuth.instanceFor(app: firestore.app).currentUser?.uid,
    );
    // Coalesce simultaneous checks (e.g. both notification channels), but never
    // cache an admission for later remote writes.
    final inFlight = <String, Future<FamilyDeviceAdmissionState>>{};
    return (uid) {
      if (!ref.mounted)
        return Future.value(FamilyDeviceAdmissionState.unavailable);
      return inFlight.putIfAbsent(uid, () async {
        try {
          final result = await guard.check(uid);
          return ref.mounted ? result : FamilyDeviceAdmissionState.unavailable;
        } finally {
          inFlight.remove(uid);
        }
      });
    };
  },
);

/// Local operations must not depend on a network response. This is not
/// permission to access the cloud; remote boundaries still check admission.
final familyLocalDeviceAdmissionProvider = Provider<FamilyDeviceAdmission>((
  ref,
) {
  final firestore = ref.watch(firestoreProvider);
  if (firestore == null) return (_) async => false;
  final store = TypedFamilyMirrorStore(ref.watch(databaseProvider));
  bool current(String uid) =>
      ref.mounted &&
      uid.isNotEmpty &&
      FirebaseAuth.instanceFor(app: firestore.app).currentUser?.uid == uid;
  return (uid) async {
    try {
      if (!current(uid)) return false;
      final conflict = await store.readConflictState(uid);
      return conflict.state == null &&
          !await store.hasPendingCloudTransfer(uid) &&
          !await store.hasPendingCloudReset(uid) &&
          current(uid);
    } catch (_) {
      return false;
    }
  };
});

final familyDeviceAdmissionProvider = Provider<FamilyDeviceAdmission>((ref) {
  final check = ref.watch(familyDeviceAdmissionStatusProvider);
  return (uid) async => await check(uid) == FamilyDeviceAdmissionState.admitted;
});

/// Change signal shared by push registrations. It never authorizes a write;
/// actual registration and remote actions still use a fresh server check.
/// Observe the current server grant rather than subscribing to retired grants.
final familyDeviceAdmissionChangesProvider = StreamProvider.autoDispose
    .family<int, String>((ref, uid) {
      if (ref.watch(appLifecycleProvider) != AppLifecycleState.resumed) {
        return const Stream.empty();
      }
      final firestore = ref.watch(firestoreProvider);
      if (firestore == null) return const Stream.empty();
      final db = ref.watch(databaseProvider);
      final store = TypedFamilyMirrorStore(db);
      final hub = ref.watch(familyScopeWatchHubProvider);
      final events = StreamController<int>();
      StreamSubscription<Object?>? member, source, grant, local;
      var generation = 0;
      var grantGeneration = 0;
      var revision = 0;
      var disposed = false;
      Object? localIdentity;
      var localInitialized = false;
      void changed() {
        if (!disposed) events.add(++revision);
      }

      void cancelGrant() {
        grantGeneration++;
        unawaited(grant?.cancel());
        grant = null;
      }

      void cancelSource() {
        generation++;
        unawaited(source?.cancel());
        source = null;
        cancelGrant();
      }

      Future<void> checkLocal() async {
        try {
          final identity = await store.readScope(uid, includeDisabled: true);
          final conflict = await store.readConflictState(uid);
          final next = (
            source: identity?.sourceId,
            lease: identity?.deviceLease,
            conflict: conflict.state,
            pendingTransfer: await store.hasPendingCloudTransfer(uid),
            pendingReset: await store.hasPendingCloudReset(uid),
          );
          if (!disposed && next != localIdentity) {
            localIdentity = next;
            if (localInitialized) changed();
            localInitialized = true;
          }
        } catch (_) {
          if (!disposed) changed();
        }
      }

      local = db.tableUpdates().listen((updates) {
        if (updates.any(
          (update) =>
              update.table == 'family_sync_identity' ||
              update.table == 'child_cloud_transfer_intent' ||
              update.table == 'child_cloud_reset_intent',
        ))
          unawaited(checkLocal());
      });
      unawaited(checkLocal());
      member =
          retryFamilyAdmissionWatch(
            () => hub
                .watch(
                  firestore,
                  firestore.doc(familyMembershipPath(uid)),
                  uid: uid,
                )
                .where(_confirmed)
                .map(
                  (doc) => (
                    role: doc.data()?['role'],
                    family: doc.data()?['familyId'],
                  ),
                )
                .distinct(),
            onUnavailable: () {
              cancelSource();
              changed();
            },
          ).listen((binding) {
            if (disposed) return;
            cancelSource();
            final family = binding.family;
            if (binding.role != 'child' ||
                family is! String ||
                family.isEmpty ||
                family.contains('/')) {
              changed();
              return;
            }
            final current = generation;
            source =
                retryFamilyAdmissionWatch(
                  () => hub
                      .watch(
                        firestore,
                        familyMirrorSource(firestore, family),
                        uid: uid,
                      )
                      .where(_confirmed)
                      .map(
                        (doc) => (
                          owner: doc.data()?['ownerUid'],
                          source: doc.data()?['sourceId'],
                        ),
                      )
                      .distinct(),
                  onUnavailable: () {
                    if (disposed || generation != current) return;
                    cancelGrant();
                    changed();
                  },
                ).listen((value) {
                  if (disposed || generation != current) return;
                  cancelGrant();
                  final id = value.source;
                  if (value.owner != uid ||
                      id is! String ||
                      !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
                    changed();
                    return;
                  }
                  final currentGrant = grantGeneration;
                  void grantChanged() {
                    if (!disposed &&
                        generation == current &&
                        grantGeneration == currentGrant)
                      changed();
                  }

                  grant = retryFamilyAdmissionWatch(
                    () => hub
                        .watch(
                          firestore,
                          familyPublicationGrant(firestore, family, id),
                          uid: uid,
                        )
                        .where(_confirmed)
                        .map(
                          (doc) => (
                            lease: doc.data()?['deviceLease'],
                            phase: doc.data()?['phase'],
                            source: doc.data()?['sourceId'],
                          ),
                        )
                        .distinct(),
                    onUnavailable: grantChanged,
                  ).listen((_) => grantChanged());
                });
          });
      ref.onDispose(() {
        disposed = true;
        cancelSource();
        unawaited(member?.cancel());
        unawaited(local?.cancel());
        unawaited(events.close());
      });
      return events.stream;
    });

/// Resubscribe only after a failed/closed stream, with bounded backoff.
Stream<T> retryFamilyAdmissionWatch<T>(
  Stream<T> Function() open, {
  required void Function() onUnavailable,
  Duration Function(int) retryDelay = familyPushRetryDelay,
}) {
  late StreamController<T> controller;
  StreamSubscription<T>? subscription;
  Timer? retry;
  var failures = 0;
  var generation = 0;
  var cancelled = false;
  void connect() {
    if (cancelled) return;
    final current = ++generation;
    void failed() {
      if (cancelled || current != generation) return;
      generation++;
      unawaited(subscription?.cancel());
      subscription = null;
      onUnavailable();
      retry = Timer(retryDelay(++failures), connect);
    }

    try {
      subscription = open().listen(
        (event) {
          if (cancelled || current != generation) return;
          failures = 0;
          controller.add(event);
        },
        onError: (Object _) => failed(),
        onDone: failed,
      );
    } catch (_) {
      failed();
    }
  }

  controller = StreamController<T>(
    onListen: connect,
    onCancel: () async {
      cancelled = true;
      generation++;
      retry?.cancel();
      await subscription?.cancel();
    },
  );
  return controller.stream;
}

/// Admission for a push registration. Offline is not a definitive revocation:
/// suppress delivery locally and retry, while a confirmed denial unregisters.
Future<bool> resolveFamilyPushAdmission(
  Future<FamilyDeviceAdmissionState> Function() check,
) async => switch (await check()) {
  FamilyDeviceAdmissionState.admitted => true,
  FamilyDeviceAdmissionState.denied => false,
  FamilyDeviceAdmissionState.unavailable => throw StateError(
    'Family device admission unavailable',
  ),
};

/// Deduplicate ordinary chat activity before touching Firestore. Only a
/// successful registration records the intent; explicit scope events force
/// revalidation, even when the token and chat scope did not change.
class FamilyPushRegistrationGate {
  String? _completedIntent;
  bool shouldCheck(
    String intent, {
    required bool force,
    required bool desired,
    required bool localReady,
  }) => force || (_completedIntent != intent && (!desired || localReady));
  void complete(String intent) => _completedIntent = intent;
}

Duration familyPushRetryDelay(int failures) {
  final seconds = 30 * (1 << (failures - 1).clamp(0, 6));
  return Duration(seconds: seconds > 1800 ? 1800 : seconds);
}
