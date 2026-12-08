import 'dart:async';

import 'package:clock/clock.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/data_sources/firestore/firestore_typed_family_mirror_transport.dart';
import '../../app/providers/app_lifecycle_state_provider.dart';
import '../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import '../../core/firebase/family_mirror_firebase_config.dart';
import '../../core/logger/logger.dart';
import '../app_mode/application_device_mode.dart';
import '../auth/google_authentication_providers.dart';
import '../ingredient_catalog/ingredient_catalog_providers.dart';
import 'family_mirror_integration.dart';
import 'family_scope_watch_hub.dart';
import 'firestore_caregiver_domain_writes.dart';
import 'remote_database_provider.dart';
import 'typed_caregiver_operation_receiver.dart';
import 'typed_family_mirror_dispatcher.dart';
import 'typed_family_mirror_ui_runtime.dart';

final typedMirrorForegroundEnabled =
    typedFamilyMirrorRequested &&
    defaultTargetPlatform == TargetPlatform.android;

/// The service overrides this in its own Riverpod container.
final typedMirrorForegroundContainerProvider = Provider<bool>((ref) => false);

final typedFamilyMirrorUiPublisherProvider =
    Provider<TypedFamilyMirrorUiPublisher?>((ref) {
      if (ref.watch(typedMirrorForegroundContainerProvider) !=
          typedMirrorForegroundEnabled) {
        return null;
      }
      final config = ref.watch(remoteDatabaseConfigProvider);
      if (config.publisherEpoch.isEmpty) return null;
      final mode = ref.watch(applicationDeviceModeProvider);
      if (mode.isLoading ||
          mode.asData?.value != ApplicationDeviceMode.patient) {
        return null;
      }
      final remote = ref.watch(remoteDatabaseProvider(config));
      if (remote == null || !remote.canPublish) return null;
      return remote.createPublisher(
        TypedFamilyMirrorStore(ref.watch(databaseProvider)),
      );
    });

final _visibleChildOwnerProvider = Provider.autoDispose<String?>((ref) {
  final foreground = ref.watch(typedMirrorForegroundContainerProvider);
  final deviceMode = ref.watch(applicationDeviceModeProvider);
  if ((!foreground &&
          ref.watch(appLifecycleProvider) != AppLifecycleState.resumed) ||
      deviceMode.asData?.value != ApplicationDeviceMode.patient ||
      deviceMode.isLoading) {
    return null;
  }
  final account = ref.watch(googleAccountProvider);
  return account.isLoading ? null : account.asData?.value?.uid;
});

/// Caregiver operations share the typed publisher's family scope. The inbox
/// lists operations from its server watches instead of polling Firestore.
final typedCaregiverOperationInboxProvider =
    Provider<WatchedCaregiverOperationInbox?>((ref) {
      if (ref.watch(typedFamilyMirrorUiPublisherProvider) == null) return null;
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      return remote == null
          ? null
          : WatchedCaregiverOperationInbox(remote.caregiverWrites);
    });

/// Minimum time between server activation attempts of the typed transport,
/// unless the account or its family binding changed meanwhile.
const typedMirrorActivationInterval = Duration(minutes: 15);

/// Delay before watching the family membership again after its watch failed.
Duration familyBindingRetryDelay(int failures) {
  const initial = Duration(seconds: 30);
  const max = Duration(minutes: 30);
  final delay = initial * (1 << (failures - 1).clamp(0, 6));
  return delay > max ? max : delay;
}

/// Keep a listener in the UI root for the lifetime of opted-in publication.
final typedFamilyMirrorUiRuntimeProvider =
    Provider.autoDispose<TypedFamilyMirrorUiRuntime?>((ref) {
      final publisher = ref.watch(typedFamilyMirrorUiPublisherProvider);
      if (publisher == null) return null;
      final db = ref.watch(databaseProvider);
      final store = TypedFamilyMirrorStore(db);
      final hub = ref.watch(familyScopeWatchHubProvider);
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      final inbox = ref.watch(typedCaregiverOperationInboxProvider);
      final operations = inbox == null
          ? null
          : TypedCaregiverOperationReceiver(
              inbox: inbox,
              db: db,
              catalog: ref.watch(catalogRepositoryProvider),
            );

      ({
        String uid,
        String source,
        int revision,
        String? family,
        String? lease,
      })?
      reconciled;
      DateTime? lastActivationAttempt;
      bool activationAllowed() {
        final last = lastActivationAttempt;
        final now = clock.now();
        if (last != null &&
            now.difference(last).abs() < typedMirrorActivationInterval) {
          return false;
        }
        lastActivationAttempt = now;
        return true;
      }

      String? observedFamily;
      var familyBindingConfirmed = false;
      StreamSubscription<Object?>? familyBinding;
      Timer? familyBindingRetry;
      var familyBindingFailures = 0;
      late final void Function(String uid) watchFamilyBinding;
      StreamSubscription<Object?>? sourceBinding;
      StreamSubscription<Object?>? grantBinding;
      Timer? sourceBindingRetry;
      Timer? grantBindingRetry;
      var sourceFailures = 0;
      var grantFailures = 0;
      var scopeWatchRevision = 0;
      var watchGeneration = 0;
      var grantGeneration = 0;
      var sourceAllowsGrant = false;
      var sourceConfirmed = false;
      ({String uid, String source, String? lease, int revision})?
      settledDisabledLease;
      ({String uid, String family, String source})? watchedGrant;

      void stopGrantWatch() {
        grantGeneration++;
        grantBindingRetry?.cancel();
        grantBindingRetry = null;
        grantFailures = 0;
        unawaited(grantBinding?.cancel());
        grantBinding = null;
      }

      void stopScopeWatch() {
        watchedGrant = null;
        watchGeneration++;
        scopeWatchRevision++;
        sourceBindingRetry?.cancel();
        sourceBindingRetry = null;
        sourceFailures = 0;
        sourceAllowsGrant = false;
        sourceConfirmed = false;
        unawaited(sourceBinding?.cancel());
        sourceBinding = null;
        stopGrantWatch();
      }

      late final TypedFamilyMirrorUiRuntime runtime;
      bool currentWatch(({String uid, String family, String source}) watched) =>
          ref.mounted &&
          watchedGrant == watched &&
          ref.read(_visibleChildOwnerProvider) == watched.uid;
      void scopeChanged() {
        scopeWatchRevision++;
        reconciled = null;
        runtime.requestReceive();
      }

      void watchGrant(({String uid, String family, String source}) watched) {
        if (remote == null ||
            !currentWatch(watched) ||
            !sourceAllowsGrant ||
            grantBinding != null ||
            grantBindingRetry != null)
          return;
        final generation = ++grantGeneration;
        bool current() =>
            currentWatch(watched) &&
            sourceAllowsGrant &&
            generation == grantGeneration;
        void retry() {
          if (!current() || grantBindingRetry != null) return;
          grantGeneration++;
          unawaited(grantBinding?.cancel());
          grantBinding = null;
          grantBindingRetry = Timer(
            familyBindingRetryDelay(++grantFailures),
            () {
              grantBindingRetry = null;
              if (currentWatch(watched) && sourceAllowsGrant)
                watchGrant(watched);
            },
          );
        }

        grantBinding = hub
            .watch(
              remote.firestore,
              familyPublicationGrant(
                remote.firestore,
                watched.family,
                watched.source,
              ),
              uid: watched.uid,
            )
            .where(
              (snapshot) =>
                  !snapshot.metadata.isFromCache &&
                  !snapshot.metadata.hasPendingWrites,
            )
            .map(
              (snapshot) => (
                source: snapshot.data()?['sourceId'],
                lease: snapshot.data()?['deviceLease'],
                revision: snapshot.data()?['consentRevision'],
                enabled: snapshot.data()?['enabled'],
                phase: snapshot.data()?['phase'],
                epoch: snapshot.data()?['publisherEpoch'],
              ),
            )
            .distinct()
            .listen(
              (_) {
                if (!current()) return;
                grantFailures = 0;
                scopeChanged();
              },
              onError: (Object _) => retry(),
              onDone: retry,
            );
      }

      void watchScope(({String uid, String family, String source}) watched) {
        if (remote == null ||
            !currentWatch(watched) ||
            sourceBinding != null ||
            sourceBindingRetry != null)
          return;
        final generation = ++watchGeneration;
        bool current() =>
            currentWatch(watched) && generation == watchGeneration;
        void retry() {
          if (!current() || sourceBindingRetry != null) return;
          watchGeneration++;
          unawaited(sourceBinding?.cancel());
          sourceBinding = null;
          sourceAllowsGrant = false;
          sourceConfirmed = false;
          stopGrantWatch();
          sourceBindingRetry = Timer(
            familyBindingRetryDelay(++sourceFailures),
            () {
              sourceBindingRetry = null;
              if (currentWatch(watched)) watchScope(watched);
            },
          );
        }

        // Source observation is independent of grant errors. A foreign source
        // must never subscribe to the retired local grant.
        sourceBinding = hub
            .watch(
              remote.firestore,
              familyMirrorSource(remote.firestore, watched.family),
              uid: watched.uid,
            )
            .where(
              (snapshot) =>
                  !snapshot.metadata.isFromCache &&
                  !snapshot.metadata.hasPendingWrites,
            )
            .map(
              (snapshot) => (
                owner: snapshot.data()?['ownerUid'],
                source: snapshot.data()?['sourceId'],
              ),
            )
            .distinct()
            .listen(
              (value) {
                if (!current()) return;
                sourceFailures = 0;
                sourceConfirmed = true;
                sourceAllowsGrant =
                    value.source == null ||
                    (value.owner == watched.uid &&
                        value.source == watched.source);
                if (sourceAllowsGrant) {
                  watchGrant(watched);
                } else {
                  stopGrantWatch();
                }
                scopeChanged();
              },
              onError: (Object _) => retry(),
              onDone: retry,
            );
      }

      int? executor;
      ({String uid, String source, String? lease})? executorIdentity;
      Future<bool> ownsExecutor(String uid) async {
        if (!ref.mounted || !await usesTypedFamilyMirror(db) || !ref.mounted)
          return false;
        final identity = await store.readScope(uid, includeDisabled: true);
        if (identity == null || !ref.mounted) return false;
        final key = (
          uid: uid,
          source: identity.sourceId,
          lease: identity.deviceLease,
        );
        // A new local source/lease requires a new executor. Do not steal an
        // assignment lost to another runtime for the same identity.
        if (executorIdentity != key) {
          executorIdentity = key;
          executor = null;
        }
        final assignment = executor ??= await store.assignExecutor();
        final latest = await store.readScope(uid, includeDisabled: true);
        return ref.mounted &&
            latest?.sourceId == key.source &&
            latest?.deviceLease == key.lease &&
            await store.isExecutor(assignment);
      }

      runtime = TypedFamilyMirrorUiRuntime(
        reconcileConsent: remote == null
            ? null
            : (uid, stillVisible) async {
                if (!stillVisible() ||
                    await store.hasPendingCloudTransfer(uid)) {
                  if (watchedGrant != null) stopScopeWatch();
                  reconciled = null;
                  return;
                }
                Future<TypedFamilyMirrorScope?> readIdentity() =>
                    store.readScope(uid, includeDisabled: true);
                var identity = await readIdentity();
                if (!stillVisible()) return;
                final conflict = await store.readConflictState(uid);
                if (identity != null &&
                    identity.deviceLease == null &&
                    conflict.state == null &&
                    await store.readScope(uid) != null &&
                    stillVisible()) {
                  await store.ensureActiveDeviceLease(identity);
                  identity = await readIdentity();
                }
                final scope = identity;

                final active = await store.readScope(uid);
                final enabled =
                    scope != null &&
                    active?.sourceId == scope.sourceId &&
                    active?.consentRevision == scope.consentRevision &&
                    active?.deviceLease == scope.deviceLease;
                final disabledKey = scope == null
                    ? null
                    : (
                        uid: uid,
                        source: scope.sourceId,
                        lease: scope.deviceLease,
                        revision: scope.consentRevision,
                      );
                final pendingClosure =
                    !enabled && await store.hasPendingClosure(uid);
                final knownForeign =
                    watchedGrant?.uid == uid &&
                    watchedGrant?.source == scope?.sourceId &&
                    sourceConfirmed &&
                    !sourceAllowsGrant;
                if (scope == null ||
                    conflict.remoteSourceId?.startsWith('restore:') == true ||
                    (!enabled &&
                        !pendingClosure &&
                        (scope.deviceLease == null ||
                            settledDisabledLease == disabledKey ||
                            knownForeign))) {
                  if (!enabled && knownForeign)
                    settledDisabledLease = disabledKey;
                  if (watchedGrant != null) stopScopeWatch();
                  reconciled = null;
                  return;
                }
                if (!stillVisible()) return;
                var typed = await usesTypedFamilyMirror(db);
                if (!typed &&
                    enabled &&
                    conflict.state == null &&
                    activationAllowed()) {
                  typed = await remote.activateTypedMirror(
                    store,
                    uid: uid,
                    stillEligible: () => ref.mounted && stillVisible(),
                  );
                }
                if (!stillVisible() ||
                    (typed && !await ownsExecutor(uid)) ||
                    !stillVisible())
                  return;
                final family = familyBindingConfirmed
                    ? observedFamily
                    : scope.familyId;
                if (family != null && family.isNotEmpty) {
                  final watched = (
                    uid: uid,
                    family: family,
                    source: scope.sourceId,
                  );
                  if (watchedGrant != watched) {
                    stopScopeWatch();
                    watchedGrant = watched;
                    watchScope(watched);
                  }
                } else if (watchedGrant != null) {
                  stopScopeWatch();
                }
                final key = (
                  uid: uid,
                  source: scope.sourceId,
                  revision: scope.consentRevision,
                  family: family,
                  lease: scope.deviceLease,
                );
                if (reconciled == key) return;
                reconciled = null;
                final watchRevision = scopeWatchRevision;
                final outcome = await remote.reconcileGrantOutcome(
                  scope: scope,
                  enabled: enabled,
                  permitted: () async {
                    // Before activation there is no publication executor, but
                    // pairing may already have committed an older grant.
                    if (!ref.mounted ||
                        !stillVisible() ||
                        (typed && !await ownsExecutor(uid))) {
                      return false;
                    }
                    final matches = await store.matchesConsent(
                      scope,
                      enabled: enabled,
                    );
                    return ref.mounted && stillVisible() && matches;
                  },
                );
                if (!stillVisible()) return;
                final latest = await readIdentity();
                if (!stillVisible() ||
                    latest?.sourceId != scope.sourceId ||
                    latest?.deviceLease != scope.deviceLease ||
                    latest?.consentRevision != scope.consentRevision ||
                    watchRevision != scopeWatchRevision)
                  return;
                if (outcome.status == ReconcileGrantStatus.foreignSource ||
                    outcome.status == ReconcileGrantStatus.superseded) {
                  if (!enabled) {
                    await store.settleRetiredClosure(scope);
                  } else {
                    await store.recordConflictState(
                      ownerUid: uid,
                      state:
                          outcome.status == ReconcileGrantStatus.foreignSource
                          ? 'foreign_source'
                          : 'superseded',
                      remoteSourceId: outcome.remoteSourceId,
                    );
                  }
                } else if (outcome.status == ReconcileGrantStatus.reconciled) {
                  final minimum = outcome.executorAssignment;
                  if (enabled && minimum != null) {
                    final adoptedIdentity = (
                      uid: uid,
                      source: scope.sourceId,
                      lease: scope.deviceLease,
                    );
                    if (executorIdentity != adoptedIdentity) {
                      executor = null;
                      executorIdentity = adoptedIdentity;
                    }
                    final currentExecutor = executor ??= await store
                        .assignExecutor();
                    final aligned = await store.alignExecutor(
                      scope,
                      currentExecutor,
                      minimum,
                    );
                    if (aligned == null) return;
                    executor = aligned;
                  }
                  await store.clearConflictState(uid);
                }
                if (!enabled &&
                    outcome.status != ReconcileGrantStatus.unavailable) {
                  settledDisabledLease = disabledKey;
                  // Disabled sharing has no publication to watch after the
                  // lease/closure has been reconciled. Push admission observes
                  // the remote scope independently when needed.
                  if (outcome.status == ReconcileGrantStatus.reconciled)
                    await store.confirmClosure(scope);
                  if (!await store.hasPendingClosure(uid)) {
                    stopScopeWatch();
                    reconciled = null;
                    return;
                  }
                }
                final familyId =
                    outcome.status == ReconcileGrantStatus.reconciled
                    ? outcome.familyId
                    : null;
                if (familyId == null) {
                  // A settled denial or missing family is not a polling loop.
                  // Source/grant/membership changes and app open invalidate it.
                  if (stillVisible() && watchRevision == scopeWatchRevision) {
                    reconciled = key;
                  }
                  return;
                }
                if ((observedFamily == null || familyId == observedFamily) &&
                    stillVisible()) {
                  if (enabled &&
                      !await store.bindPublicationFamily(scope, familyId)) {
                    return;
                  }
                  await store.confirmClosure(scope);
                  if (watchRevision == scopeWatchRevision) reconciled = key;
                  if (enabled && !typed && ref.mounted && stillVisible()) {
                    await remote.activateTypedMirror(
                      store,
                      uid: uid,
                      stillEligible: () => ref.mounted && stillVisible(),
                    );
                  }
                }
              },
        receiveOperations: operations == null
            ? null
            : (scope, {required permitted}) =>
                  operations.receivePending(scope, permitted: permitted),
        watchOperations: inbox == null || operations == null
            ? null
            : inbox.watch,
        publisher: publisher,
        onAppOpened: () {
          lastActivationAttempt = null;
          reconciled = null;
          final uid = ref.read(_visibleChildOwnerProvider);
          if (familyBindingRetry != null && uid != null) {
            familyBindingRetry?.cancel();
            familyBindingRetry = null;
            watchFamilyBinding(uid);
          }
          final watched = watchedGrant;
          if (watched != null) {
            if (sourceBindingRetry != null) {
              sourceBindingRetry?.cancel();
              sourceBindingRetry = null;
              watchScope(watched);
            } else if (grantBindingRetry != null) {
              grantBindingRetry?.cancel();
              grantBindingRetry = null;
              watchGrant(watched);
            }
          }
        },
        // The service has no UI connection to watch for; its local wakes come
        // from the AAPS data rhythm and from the UI's explicit requests.
        pollInterval: ref.watch(typedMirrorForegroundContainerProvider)
            ? null
            : const Duration(seconds: 15),
        readScope: (uid) async {
          if (!await ownsExecutor(uid) ||
              !ref.mounted ||
              ref.read(_visibleChildOwnerProvider) != uid) {
            return null;
          }
          if (await store.hasPendingCloudTransfer(uid) ||
              (await store.readConflictState(uid)).state != null) {
            return null;
          }
          final scope = await store.readScope(
            uid,
            executorAssignment: executor,
          );
          if (!ref.mounted || ref.read(_visibleChildOwnerProvider) != uid) {
            return null;
          }
          if (remote != null &&
              (scope?.familyId == null ||
                  familyBindingConfirmed &&
                      scope?.familyId != observedFamily)) {
            return null;
          }
          return scope;
        },
        onError: (operation, error, _) {
          if (error is TypedMirrorSourceSupersededException) {
            // Retry reconciliation on the existing backoff, not on every
            // local wake. Only a result for the current identity may set
            // conflict state; a delayed failure can belong to a retired lease.
            reconciled = null;
          }
          final reason = error is FirebaseException
              ? '${error.plugin}/${error.code}'
              : error.runtimeType.toString();
          Log.w(
            'TypedFamilyMirror',
            'Family mirror could not $operation ($reason)',
          );
        },
      );

      final mirrorTables = {
        'family_sync_identity',
        for (final integration in familyMirrorIntegrations) integration.table,
      };
      final changes = db.tableUpdates().listen((updates) {
        // During a failure backoff the retry publishes these changes too.
        if (updates.any((update) => mirrorTables.contains(update.table))) {
          runtime.requestSync();
        }
      });
      ref.onDispose(() {
        runtime.dispose();
        unawaited(changes.cancel());
        unawaited(familyBinding?.cancel());
        familyBindingRetry?.cancel();
        stopScopeWatch();
      });
      late final void Function(String uid) watchFamilyBindingLater;
      watchFamilyBinding = (String uid) {
        final firestore = remote?.firestore;
        if (firestore == null) return;
        familyBinding = hub
            .watch(
              firestore,
              firestore.doc(familyMembershipPath(uid)),
              uid: uid,
            )
            .where(
              (snapshot) =>
                  !snapshot.metadata.isFromCache &&
                  !snapshot.metadata.hasPendingWrites,
            )
            .map((snapshot) => snapshot.data()?['familyId'])
            .distinct()
            .listen(
              (family) {
                if (!ref.mounted ||
                    ref.read(_visibleChildOwnerProvider) != uid) {
                  return;
                }
                familyBindingFailures = 0;
                final nextFamily = family is String ? family : null;
                if (nextFamily != observedFamily) settledDisabledLease = null;
                if (watchedGrant != null && watchedGrant?.family != nextFamily)
                  stopScopeWatch();
                familyBindingConfirmed = true;
                observedFamily = nextFamily;
                scopeWatchRevision++;
                reconciled = null;
                lastActivationAttempt = null;
                runtime.requestReceive();
              },
              onError: (Object error) {
                Log.w(
                  'TypedFamilyMirror',
                  'Family binding watch failed (${error.runtimeType})',
                );
                watchFamilyBindingLater(uid);
              },
              onDone: () => watchFamilyBindingLater(uid),
            );
      };

      watchFamilyBindingLater = (uid) {
        if (!ref.mounted ||
            ref.read(_visibleChildOwnerProvider) != uid ||
            familyBindingRetry != null)
          return;
        unawaited(familyBinding?.cancel());
        familyBinding = null;
        familyBindingRetry?.cancel();
        familyBindingRetry = Timer(
          familyBindingRetryDelay(++familyBindingFailures),
          () {
            familyBindingRetry = null;
            if (ref.mounted && ref.read(_visibleChildOwnerProvider) == uid) {
              watchFamilyBinding(uid);
            }
          },
        );
      };

      ref.listen(_visibleChildOwnerProvider, (_, uid) {
        unawaited(familyBinding?.cancel());
        familyBinding = null;
        familyBindingRetry?.cancel();
        familyBindingRetry = null;
        familyBindingFailures = 0;
        stopScopeWatch();
        reconciled = null;
        lastActivationAttempt = null;
        observedFamily = null;
        familyBindingConfirmed = false;
        settledDisabledLease = null;
        runtime.setVisibleAccount(uid);
        if (uid == null) return;
        watchFamilyBinding(uid);
      }, fireImmediately: true);
      return runtime;
    });
