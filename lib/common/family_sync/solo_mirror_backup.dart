import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';

import '../../core/data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import '../../core/drift/database_impl.dart';
import '../../core/domain/model/meal_status_flow.dart';
import '../../core/drift/family_sync/family_mirror_projection_sql.dart';
import '../../core/drift/family_sync/import_child_mirror_restore.dart';
import 'solo_mirror_snapshot.dart';

/// Manual snapshot backup for an account with no family membership.
/// Never starts family mirroring, transfers a device lease, or dispatches
/// clinical operations. The caller must obtain explicit user confirmation.
class SoloMirrorBackup {
  const SoloMirrorBackup({
    required this.db,
    required this.store,
    required this.currentUid,
    this.backupDirectoryProvider,
    this.hasCloudConsent,
  });

  final DatabaseImpl db;
  final SoloMirrorStore store;
  final String? Function() currentUid;
  final Future<Directory> Function()? backupDirectoryProvider;

  /// Rechecked before every upload batch; withdrawal stops a running backup.
  final Future<bool> Function(String uid)? hasCloudConsent;

  bool _ownsAccount(String uid) => uid.isNotEmpty && currentUid() == uid;

  Future<bool> _permitted(String uid) async =>
      _ownsAccount(uid) &&
      await store.hasNoMembership(uid) &&
      currentUid() == uid;

  Future<void> _ensurePermitted(String uid) async {
    if (!await _permitted(uid)) {
      throw StateError(
        'Solo backup requires the current account without a family',
      );
    }
  }

  Future<bool> _localPermitted(String uid) async {
    if (!_ownsAccount(uid)) return false;
    await _ensureLocalScope(uid);
    return _ownsAccount(uid);
  }

  Future<void> _ensureLocalScope(String uid) async {
    final identity = await db.customSelect('''
      SELECT owner_uid, enabled,
      EXISTS(SELECT 1 FROM typed_family_mirror_destination)
      AS has_family_destination FROM family_sync_identity WHERE singleton=1
    ''').getSingle();
    final owner = identity.readNullable<String>('owner_uid');
    if (owner != null && owner != uid ||
        identity.read<int>('enabled') != 0 ||
        identity.read<int>('has_family_destination') != 0) {
      throw StateError('Local database has an existing family mirror');
    }
  }

  Future<void> _ensureIdle() async {
    final active = await db
        .customSelect(
          "SELECT EXISTS(SELECT 1 FROM meal WHERE purpose='meal' AND status IN (${mealStatusesBlockingAnotherMealActivation.map((status) => "'$status'").join(',')})) OR EXISTS(SELECT 1 FROM activity_log WHERE ended_at IS NULL) AS active",
        )
        .getSingle();
    if (active.read<int>('active') != 0)
      throw StateError('Local workflows are still active');
  }

  Future<SoloMirrorHead?> probe(String uid) async {
    await _ensurePermitted(uid);
    await _ensureLocalScope(uid);
    final head = await store.readHead(uid);
    if (!await _localPermitted(uid))
      throw StateError('Solo backup account changed');
    return head;
  }

  /// Owner-only probe for deleting an old snapshot, even after joining a family.
  /// This does not grant permission to restore or publish.
  Future<SoloMirrorHead?> probeForDeletion(String uid) async {
    if (!_ownsAccount(uid)) throw StateError('Solo backup account changed');
    final head = await store.readHead(uid);
    if (!_ownsAccount(uid)) throw StateError('Solo backup account changed');
    return head;
  }

  /// The expected head must be the exact result of the consent screen's probe.
  /// A concurrent backup causes publication to fail rather than silently replace it.
  Future<SoloMirrorHead> backup({
    required String uid,
    required SoloMirrorHead? expectedHead,
    required bool userConfirmed,
  }) async => (await backupWithCleanup(
    uid: uid,
    expectedHead: expectedHead,
    userConfirmed: userConfirmed,
  )).head;

  Future<SoloMirrorBackupResult> backupWithCleanup({
    required String uid,
    required SoloMirrorHead? expectedHead,
    required bool userConfirmed,
  }) async {
    if (!userConfirmed) throw StateError('Explicit backup consent required');
    await _ensurePermitted(uid);
    final current = await store.readHead(uid);
    if (expectedHead == null
        ? current != null
        : !expectedHead.matches(current)) {
      throw StateError('Solo backup changed; check again');
    }
    final records = await db.transaction(() async {
      await _ensureLocalScope(uid);
      if (expectedHead != null &&
          expectedHead.recordCount > 0 &&
          await countLocalChildUserRecords(db) == 0) {
        throw StateError(
          'Refusing to replace a nonempty backup with an empty local database',
        );
      }
      return captureSoloMirrorRecords(db);
    });
    if (!await _localPermitted(uid))
      throw StateError('Solo backup scope changed');
    final snapshot = CapturedSoloMirrorSnapshot.capture(
      newSoloMirrorGenerationId(),
      records,
    );
    final head = snapshot.head;
    // Before replacing the previously recoverable generation, rehearse the
    // exact projection against the real importer in an empty memory database.
    final staging = DatabaseImpl(NativeDatabase.memory());
    try {
      await importChildMirrorRestore(
        staging,
        snapshot: _asDownloadedSnapshot(uid, snapshot.records),
        targetDeviceLease: newSoloMirrorGenerationId(),
        targetConsentRevision: 1,
        targetEnabled: false,
        installFamilyDestination: false,
        validateStaging: false,
      );
    } finally {
      await staging.close();
    }
    await store.publish(
      uid: uid,
      expected: expectedHead,
      snapshot: snapshot,
      // Every staging write and the final publication are membership-gated
      // by server rules. Per-batch checks add the local scope/account and consent.
      permitted: () async =>
          await _localPermitted(uid) &&
          (hasCloudConsent == null || await hasCloudConsent!(uid)),
    );
    // A committed backup remains useful even if retention cleanup fails.
    SoloMirrorCleanupResult cleanup;
    try {
      cleanup = await store.cleanupInactive(
        uid: uid,
        activeGenerationId: head.generationId,
        permitted: () async => _ownsAccount(uid),
      );
    } catch (_) {
      cleanup = const SoloMirrorCleanupResult(scanFailed: true);
    }
    return SoloMirrorBackupResult(head, cleanup);
  }

  /// Delete the confirmed active head (or retry cleanup when it is absent).
  /// Never changes local records or deletes another device's current backup.
  Future<SoloMirrorCleanupResult> delete({
    required String uid,
    required SoloMirrorHead? expectedHead,
    required bool userConfirmed,
  }) async {
    if (!userConfirmed) throw StateError('Explicit deletion consent required');
    if (!_ownsAccount(uid)) throw StateError('Solo backup account changed');
    return store.deleteSnapshot(
      uid: uid,
      expected: expectedHead,
      permitted: () async => _ownsAccount(uid),
    );
  }

  /// Restore a confirmed immutable generation, replacing local records only
  /// after the common staging validator and a local recovery backup.
  Future<ChildMirrorImportResult> restore({
    required String uid,
    required SoloMirrorHead expectedHead,
    required bool userConfirmed,
    bool allowReplaceLocalData = false,
    bool requireIdle = false,
  }) async {
    if (!userConfirmed) throw StateError('Explicit restore consent required');
    await _ensurePermitted(uid);
    await _ensureLocalScope(uid);
    if (requireIdle) await _ensureIdle();
    await ensureNoPendingLocalRestoreOperations(db);
    if (expectedHead.recordCount == 0 &&
        await countLocalChildUserRecords(db) > 0) {
      throw StateError(
        'Refusing to replace a nonempty local database with an empty backup',
      );
    }
    if (!expectedHead.matches(await store.readHead(uid))) {
      throw StateError('Solo backup changed; check again');
    }
    // Restoring brings the user's own backup back to the phone at their
    // explicit request; only uploads need the backup consent, so a fresh
    // install can restore before consenting again.
    final records = await store.download(
      uid: uid,
      head: expectedHead,
      permitted: () => _localPermitted(uid),
    );
    expectedHead.verify(records);
    if (!await _localPermitted(uid))
      throw StateError('Solo backup scope changed');
    return importChildMirrorRestore(
      db,
      snapshot: _asDownloadedSnapshot(uid, records),
      targetDeviceLease: newSoloMirrorGenerationId(),
      targetConsentRevision: 1,
      targetEnabled: false,
      installFamilyDestination: false,
      allowReplaceLocalData: allowReplaceLocalData,
      backupDirectoryProvider: backupDirectoryProvider,
      isCurrentAccount: () async => currentUid() == uid,
      beforeReplaceLocalData: () async {
        await _ensureLocalScope(uid);
        if (requireIdle) await _ensureIdle();
        if (expectedHead.recordCount == 0 &&
            await countLocalChildUserRecords(db) > 0) {
          throw StateError(
            'Refusing to replace local data with an empty backup',
          );
        }
      },
      beforeCommit: () async {
        // Recheck the exact immutable generation once, not on each importer
        // account check; the local account guard remains cheap and immediate.
        if (!_ownsAccount(uid)) throw StateError('Solo backup account changed');
        final (
          head,
          permitted,
        ) = await Future.wait<Object?>([store.readHead(uid), _permitted(uid)])
            .timeout(const Duration(seconds: 5))
            .then(
              (results) => (results[0] as SoloMirrorHead?, results[1] as bool),
            );
        if (!expectedHead.matches(head) || !permitted || currentUid() != uid) {
          throw StateError('Solo backup changed before commit');
        }
      },
    );
  }
}

DownloadedChildMirrorSnapshot _asDownloadedSnapshot(
  String uid,
  List<SoloMirrorRecord> records,
) {
  final byKind = <String, List<DownloadedMirrorRecord>>{
    for (final integration in soloMirrorIntegrations) integration.kind: [],
  };
  for (final record in records) {
    byKind[record.kind]!.add(
      DownloadedMirrorRecord(
        kind: record.kind,
        id: record.id,
        mirrorId: record.id,
        payload: record.payload,
      ),
    );
  }
  return DownloadedChildMirrorSnapshot(
    familyId: '',
    ownerUid: uid,
    sourceId: newSoloMirrorGenerationId(),
    consentRevision: 1,
    grantEnabled: false,
    recordsByKind: byKind,
    activeWorkflowLockIds: const [],
  );
}

/// Reads only contract-selected fields inside one Drift read transaction.
/// Primary/foreign IDs are domain relationships, not transport identities.
Future<List<SoloMirrorRecord>> captureSoloMirrorRecords(DatabaseImpl db) =>
    db.transaction(() async {
      final records = <SoloMirrorRecord>[];
      for (final integration in soloMirrorIntegrations) {
        final rows = await db.customSelect('''
          SELECT ${familyMirrorKeySql(integration)} AS entity_id,
                 ${familyMirrorPayloadSql(integration)} AS payload
          FROM "${integration.table}"
          WHERE ${familyMirrorEligibleSql(integration)}
        ''').get();
        for (final row in rows) {
          records.add(
            SoloMirrorRecord(
              kind: integration.kind,
              id: row.read<String>('entity_id'),
              payload: Map<String, Object?>.from(
                jsonDecode(row.read<String>('payload')) as Map,
              ),
            ),
          );
        }
        if (records.length > SoloMirrorHead.maxRecords) {
          throw StateError('Solo backup exceeds the supported record limit');
        }
      }
      return records;
    });
