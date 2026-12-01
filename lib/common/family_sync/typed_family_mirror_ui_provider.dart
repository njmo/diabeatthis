import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';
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

/// Caregiver operations share the typed publisher's family scope.
final typedCaregiverOperationInboxProvider =
    Provider<CaregiverDomainOperationInbox?>((ref) {
      if (ref.watch(typedFamilyMirrorUiPublisherProvider) == null) return null;
      final config = ref.watch(remoteDatabaseConfigProvider);
      return ref.watch(remoteDatabaseProvider(config))?.caregiverInbox;
    });

/// Keep a listener in the UI root for the lifetime of opted-in publication.
final typedFamilyMirrorUiRuntimeProvider =
    Provider.autoDispose<TypedFamilyMirrorUiRuntime?>((ref) {
      final publisher = ref.watch(typedFamilyMirrorUiPublisherProvider);
      if (publisher == null) return null;
      final db = ref.watch(databaseProvider);
      final store = TypedFamilyMirrorStore(db);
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

      ({String uid, String source, int revision, String? family})? reconciled;
      String? observedFamily;
      StreamSubscription<Object?>? familyBinding;
      int? executor;
      Future<bool> ownsExecutor() async {
        if (!ref.mounted || !await usesTypedFamilyMirror(db) || !ref.mounted) {
          return false;
        }
        final assignment = executor ??= await store.assignExecutor();
        return ref.mounted && await store.isExecutor(assignment);
      }

      final runtime = TypedFamilyMirrorUiRuntime(
        reconcileConsent: remote == null
            ? null
            : (uid, stillVisible) async {
                if (!stillVisible()) return;
                var typed = await usesTypedFamilyMirror(db);
                if (!typed) {
                  typed = await remote.activateTypedMirror(
                    store,
                    uid: uid,
                    stillEligible: () => ref.mounted && stillVisible(),
                  );
                }
                if (!stillVisible() ||
                    (typed && !await ownsExecutor()) ||
                    !stillVisible()) {
                  return;
                }
                Future<TypedFamilyMirrorScope?> readIdentity() =>
                    store.readScope(uid, includeDisabled: true);
                final scope = await readIdentity();
                if (scope == null || !stillVisible()) return;
                final active = await store.readScope(uid);
                final enabled =
                    active?.sourceId == scope.sourceId &&
                    active?.consentRevision == scope.consentRevision;
                final key = (
                  uid: uid,
                  source: scope.sourceId,
                  revision: scope.consentRevision,
                  family: observedFamily,
                );
                if (reconciled == key) return;
                reconciled = null;
                final familyId = await remote.reconcileGrant(
                  scope: scope,
                  enabled: enabled,
                  permitted: () async {
                    // Before activation there is no publication executor, but
                    // pairing may already have committed an older grant.
                    if (!ref.mounted ||
                        !stillVisible() ||
                        (typed && !await ownsExecutor())) {
                      return false;
                    }
                    final matches = await store.matchesConsent(
                      scope,
                      enabled: enabled,
                    );
                    return ref.mounted && stillVisible() && matches;
                  },
                );
                if (familyId != null &&
                    (observedFamily == null || familyId == observedFamily) &&
                    stillVisible()) {
                  if (enabled &&
                      !await store.bindPublicationFamily(scope, familyId)) {
                    return;
                  }
                  await store.confirmClosure(scope);
                  reconciled = (
                    uid: uid,
                    source: scope.sourceId,
                    revision: scope.consentRevision,
                    family: familyId,
                  );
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
        watchOperations: remote == null || operations == null
            ? null
            : (scope) => remote.caregiverWrites.watchPendingKinds(scope),
        publisher: publisher,
        readScope: (uid) async {
          if (!await ownsExecutor() ||
              !ref.mounted ||
              ref.read(_visibleChildOwnerProvider) != uid) {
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
                  observedFamily != null &&
                      scope?.familyId != observedFamily)) {
            return null;
          }
          return scope;
        },
        onError: (operation, error, _) {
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
        if (updates.any((update) => mirrorTables.contains(update.table))) {
          runtime.requestSync();
        }
      });
      ref.onDispose(() {
        runtime.dispose();
        unawaited(changes.cancel());
        unawaited(familyBinding?.cancel());
      });
      ref.listen(_visibleChildOwnerProvider, (_, uid) {
        unawaited(familyBinding?.cancel());
        familyBinding = null;
        reconciled = null;
        observedFamily = null;
        runtime.setVisibleAccount(uid);
        if (uid == null || remote == null) return;
        familyBinding = remote.firestore
            .doc(familyMembershipPath(uid))
            .snapshots()
            .where((snapshot) => !snapshot.metadata.isFromCache)
            .map((snapshot) => snapshot.data()?['familyId'])
            .distinct()
            .listen(
              (family) {
                if (!ref.mounted ||
                    ref.read(_visibleChildOwnerProvider) != uid) {
                  return;
                }
                observedFamily = family is String ? family : null;
                reconciled = null;
                runtime.requestSync();
              },
              onError: (Object error) {
                Log.w(
                  'TypedFamilyMirror',
                  'Family binding watch failed (${error.runtimeType})',
                );
              },
            );
      }, fireImmediately: true);
      return runtime;
    });
