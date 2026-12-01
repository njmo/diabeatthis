import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_meal_restore_store.dart';
import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/export_family_meal_restore.dart';
import '../../core/drift/providers/database_provider.dart';
import '../app_mode/application_device_mode.dart';
import 'family_restore_manifest.dart';

final childMealRestoreProvider = Provider.autoDispose<ChildMealRestore>((ref) {
  return ChildMealRestore(
    ref.watch(databaseProvider),
    FirebaseFirestore.instance,
    currentChildUid: () async {
      if (!ref.mounted) return null;
      final mode = await ref.read(applicationDeviceModeProvider.future);
      if (!ref.mounted || mode != ApplicationDeviceMode.patient) return null;
      return FirebaseAuth.instance.currentUser?.uid;
    },
  );
});

/// Explicit operations for an active child account. Download only stages data.
class ChildMealRestore {
  ChildMealRestore(this._db, this._firestore, {required this.currentChildUid})
    : _store = FirestoreMealRestoreStore(_firestore);

  final DatabaseImpl _db;
  final FirebaseFirestore _firestore;
  final FirestoreMealRestoreStore _store;
  final Future<String?> Function() currentChildUid;

  Future<({String uid, String familyId})> _resolveScope() async {
    final uid = await currentChildUid();
    if (uid == null) throw StateError('No active child account');
    final account = await _firestore
        .doc(familyMembershipPath(uid))
        .get(const GetOptions(source: Source.server));
    final data = account.data();
    final familyId = data?['familyId'];
    if (data?['role'] != 'child' ||
        familyId is! String ||
        familyId.isEmpty ||
        account.metadata.hasPendingWrites ||
        account.metadata.isFromCache ||
        await currentChildUid() != uid) {
      throw StateError('No active child family');
    }
    return (uid: uid, familyId: familyId);
  }

  Future<FamilyRestoreManifest> publish({required String generationId}) async {
    final scope = await _resolveScope();
    final initialIdentity = await _db
        .customSelect(
          'SELECT enabled, enabled_revision FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    if (initialIdentity.read<int>('enabled') != 1) {
      throw StateError('Family mirror is disabled');
    }
    final consentRevision = initialIdentity.read<int>('enabled_revision');
    final snapshot = await exportFamilyMealRestore(
      _db,
      ownerUid: scope.uid,
      generationId: generationId,
    );
    Future<bool> canPublish() async {
      if (await currentChildUid() != scope.uid) return false;
      final identity = await _db
          .customSelect(
            'SELECT owner_uid, source_id, enabled, enabled_revision FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      return identity.readNullable<String>('owner_uid') == scope.uid &&
          identity.read<String>('source_id') == snapshot.manifest.sourceId &&
          identity.read<int>('enabled') == 1 &&
          identity.read<int>('enabled_revision') == consentRevision;
    }

    await _store.publish(
      familyId: scope.familyId,
      childUid: scope.uid,
      sourceId: snapshot.manifest.sourceId,
      manifest: snapshot.manifest,
      rows: snapshot.rows,
      omittedLocalWizardLinks: snapshot.omittedLocalWizardLinks,
      isCurrentScope: canPublish,
    );
    if (!await canPublish() || await _resolveScope() != scope) {
      throw StateError('Restore scope changed');
    }
    return snapshot.manifest;
  }

  Future<
    ({
      FamilyRestoreManifest manifest,
      RestoreRows rows,
      int omittedLocalWizardLinks,
    })
  >
  download({required String sourceId, required String generationId}) async {
    final scope = await _resolveScope();
    final snapshot = await _store.download(
      familyId: scope.familyId,
      childUid: scope.uid,
      sourceId: sourceId,
      generationId: generationId,
      isCurrentScope: () async => await currentChildUid() == scope.uid,
    );
    if (await _resolveScope() != scope) {
      throw StateError('Restore scope changed');
    }
    return snapshot;
  }
}
