import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/firestore_solo_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import '../privacy/data_consent.dart';
import 'remote_database_provider.dart';
import 'solo_mirror_backup.dart';

final soloMirrorBackupProvider = Provider<SoloMirrorBackup?>((ref) {
  final remote = ref.watch(
    remoteDatabaseProvider(ref.watch(remoteDatabaseConfigProvider)),
  );
  if (remote == null || !remote.canPublish) return null;
  return SoloMirrorBackup(
    db: ref.watch(databaseProvider),
    store: FirestoreSoloMirrorStore(remote.firestore),
    currentUid: remote.currentUid,
    hasCloudConsent: (uid) => ref
        .read(dataConsentStoreProvider)
        .has(DataConsentScope.backup, subject: uid),
  );
});
