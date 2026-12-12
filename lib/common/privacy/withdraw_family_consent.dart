import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/database.dart';
import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import '../family_sync/request_family_mirror_sync.dart';
import 'data_consent.dart';

/// Withdraws family sharing consent and turns off this account's family sharing, so
/// caregivers lose access to new and not yet fetched data. The family runtime
/// then closes the server grant, as when sharing is switched off by hand.
Future<void> withdrawFamilyConsent(WidgetRef ref, {String? subject}) async {
  final store = ref.read(dataConsentStoreProvider);
  final who = subject ?? store.currentSubject;
  await store.revoke(DataConsentScope.family, subject: who);
  await stopFamilySharingFor(
    ref.read(databaseProvider),
    ref.read(patientAppDatabaseProvider),
    who,
  );
}

/// Turns off family sharing owned by [uid] on this phone, after its consent
/// was withdrawn here or on another phone.
Future<void> stopFamilySharingFor(
  DatabaseImpl db,
  Database patientDatabase,
  String uid,
) async {
  if (uid == localConsentSubject) return;
  final row = await db
      .customSelect(
        'SELECT owner_uid, enabled, source_id, enabled_revision '
        'FROM family_sync_identity WHERE singleton=1',
      )
      .getSingleOrNull();
  if (row == null ||
      row.readNullable<String>('owner_uid') != uid ||
      row.read<int>('enabled') != 1) {
    return;
  }
  await patientDatabase.cancelMirroringQueue();
  final store = TypedFamilyMirrorStore(db);
  await store.disableSharing(
    uid,
    expectedSource: row.read<String>('source_id'),
    expectedRevision: row.read<int>('enabled_revision'),
  );
  await requestFamilyMirrorSync(db, cancelPendingRun: true);
}
