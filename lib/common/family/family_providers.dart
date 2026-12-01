import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import '../app_mode/application_device_mode.dart';
import '../auth/google_authentication_providers.dart';
import '../auth/load_firebase_callable_identity.dart';
import '../backend/authenticated_callable_transport.dart';
import '../family_sync/remote_database_provider.dart';
import 'family_status.dart';
import 'firebase_family_repository.dart';
import 'firestore_family_status_reader.dart';
import 'secure_family_repository.dart';

final authenticatedFamilyTransportProvider =
    Provider.autoDispose<AuthenticatedCallableTransport>((ref) {
      final client = http.Client();
      ref.onDispose(client.close);
      return AuthenticatedCallableTransport(
        client: client,
        projectId: Firebase.apps.isEmpty
            ? ''
            : Firebase.app().options.projectId,
        currentUid: ref.watch(currentFirebaseUidProvider),
        identity: () async {
          if (Firebase.apps.isEmpty) {
            throw const CallableFailure('unauthenticated');
          }
          return loadFirebaseCallableIdentity();
        },
      );
    });

final _familyStatusSourceProvider = Provider<FirestoreFamilyStatusReader?>((
  ref,
) {
  final firestore = ref.watch(firestoreProvider);
  if (firestore == null) return null;
  final auth = FirebaseAuth.instanceFor(app: firestore.app);
  return FirestoreFamilyStatusReader(firestore, () => auth.currentUser?.uid);
});

final familyStatusReaderProvider =
    Provider<Future<Map<String, dynamic>> Function({String? expectedUid})>((
      ref,
    ) {
      final reader = ref.watch(_familyStatusSourceProvider);
      return ({expectedUid}) {
        if (reader == null) throw StateError('Firebase is unavailable');
        return reader.read(expectedUid: expectedUid);
      };
    });

final secureFamilyRepositoryProvider =
    Provider.autoDispose<SecureFamilyRepository>((ref) {
      final uid = ref.watch(
        googleAccountProvider.select((account) => account.asData?.value?.uid),
      );
      final reader = ref.watch(_familyStatusSourceProvider);

      final repository = FirebaseFamilyRepository(
        ref.watch(authenticatedFamilyTransportProvider),
        readStatus: () =>
            ref.read(familyStatusReaderProvider)(expectedUid: uid),
        readObservedStatus: reader == null
            ? null
            : (observe) => reader.read(expectedUid: uid, observe: observe),
        watchDocument: reader?.watchDocument,
        readInitialMirrorConsent: (uid) async {
          if (ref.read(applicationDeviceModeProvider).asData?.value !=
              ApplicationDeviceMode.patient) {
            return null;
          }
          final config = ref.read(remoteDatabaseConfigProvider);
          final remote = ref.read(remoteDatabaseProvider(config));
          if (remote == null ||
              !remote.canPublish ||
              remote.currentUid() != uid) {
            return null;
          }
          final store = TypedFamilyMirrorStore(ref.read(databaseProvider));
          final scope = await store.readScope(uid);
          if (scope == null || scope.consentRevision < 1) return null;
          return {
            'sourceId': scope.sourceId,
            'consentRevision': scope.consentRevision,
            'publisherEpoch': config.publisherEpoch,
          };
        },
      );
      ref.onDispose(repository.dispose);
      return repository;
    });

/// Empty membership must come from the server, never from a loading/error state.
final secureFamilyStatusProvider = StreamProvider.autoDispose
    .family<FamilyStatus, String>((ref, uid) {
      final account = ref.watch(googleAccountProvider);
      if (account.isLoading ||
          account.hasError ||
          account.asData?.value?.uid != uid) {
        return const Stream<FamilyStatus>.empty();
      }
      return ref.watch(secureFamilyRepositoryProvider).watchStatus();
    });
