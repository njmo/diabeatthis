import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import '../auth/google_authentication_providers.dart';
import '../family_sync/request_family_mirror_sync.dart';
import 'data_consent.dart';

/// Withdraws family sharing consent and turns off this account's family sharing, so
/// caregivers lose access to new and not yet fetched data. The family runtime
/// then closes the server grant, as when sharing is switched off by hand.
Future<void> withdrawFamilyConsent(WidgetRef ref) async {
  await ref.read(dataConsentStoreProvider).revoke(DataConsentScope.family);
  final uid = ref.read(googleAccountProvider).asData?.value?.uid;
  if (uid == null) return;
  final db = ref.read(databaseProvider);
  final row = await db
      .customSelect(
        'SELECT owner_uid, enabled FROM family_sync_identity WHERE singleton=1',
      )
      .getSingleOrNull();
  if (row == null ||
      row.readNullable<String>('owner_uid') != uid ||
      row.read<int>('enabled') != 1) {
    return;
  }
  await ref.read(patientAppDatabaseProvider).cancelMirroringQueue();
  final store = TypedFamilyMirrorStore(db);
  await store.disableSharing(uid);
  await store.clearConflictState(uid);
  await requestFamilyMirrorSync(db, cancelPendingRun: true);
}
