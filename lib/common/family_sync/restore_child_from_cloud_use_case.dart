import 'dart:io';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import '../../core/data_sources/firestore/family_membership_path.dart';
import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/import_child_mirror_restore.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../core/drift/providers/database_provider.dart';
import 'remote_database_provider.dart';
import 'request_family_mirror_sync.dart';

final restoreChildFromCloudUseCaseProvider =
    Provider<RestoreChildFromCloudUseCase>((ref) {
      final db = ref.watch(databaseProvider);
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      return RestoreChildFromCloudUseCase(db: db, remote: remote);
    });

class RestoreChildFromCloudResult {
  const RestoreChildFromCloudResult({
    required this.restored,
    required this.restoredRowCount,
    this.sourceId,
    this.familyId,
    this.backupFilePath,
    this.grantEnabled,
    this.alreadyInstalled = false,
    this.transferPending = false,
    this.transferPhase,
    this.deviceLease,
    this.remoteRecordCount,
    this.remoteTransferInProgress = false,
    this.intentPending = false,
    this.consentRevision,
    this.leaseCounter,
    this.sourceSequence,
  });

  final bool restored;
  final int restoredRowCount;
  final String? sourceId;
  final String? familyId;
  final String? backupFilePath;
  final bool? grantEnabled;
  final bool alreadyInstalled;
  final bool transferPending;
  final String? transferPhase;
  final String? deviceLease;
  final int? remoteRecordCount;
  final bool remoteTransferInProgress;
  final bool intentPending;
  final int? consentRevision;
  final int? leaseCounter;
  final int? sourceSequence;
}

/// Synchronizes an existing child cloud mirror into local Drift and atomically
/// takes over publication ownership (`deviceLease`) before normal syncing begins.
class RestoreChildFromCloudUseCase {
  const RestoreChildFromCloudUseCase({
    required this.db,
    required this.remote,
    this.backupDirectoryProvider,
    this.downloader,
  });

  final DatabaseImpl db;
  final FirestoreRemoteDatabase? remote;
  final Future<Directory> Function()? backupDirectoryProvider;
  final FirestoreChildMirrorRestoreDownloader? downloader;

  FirestoreChildMirrorRestoreDownloader _downloader(
    FirestoreRemoteDatabase remote,
  ) => downloader ?? FirestoreChildMirrorRestoreDownloader(remote.firestore);

  Future<void> _ensureIntentTable() => db.customStatement(
    '''CREATE TABLE IF NOT EXISTS child_cloud_transfer_intent (
    owner_uid TEXT PRIMARY KEY NOT NULL, family_id TEXT NOT NULL,
    source_id TEXT NOT NULL, new_lease TEXT NOT NULL,
    previous_lease TEXT, previous_counter INTEGER, previous_phase TEXT,
    consent_revision INTEGER NOT NULL, grant_enabled INTEGER NOT NULL,
    replace_local INTEGER NOT NULL, backup_path TEXT
  )''',
  );

  Future<QueryRow?> _readIntent(String owner) async {
    await _ensureIntentTable();
    return db
        .customSelect(
          'SELECT * FROM child_cloud_transfer_intent WHERE owner_uid=?',
          variables: [Variable(owner)],
        )
        .getSingleOrNull();
  }

  /// Local-only hint for rendering recovery controls, even before import.
  /// Server verification is still mandatory before resuming.
  Future<bool> hasPendingLocalTransfer(String uid) async =>
      await _readIntent(uid) != null;

  Future<void> _deleteIntent(QueryRow? intent) async {
    if (intent == null) return;
    await db.customStatement(
      'DELETE FROM child_cloud_transfer_intent WHERE owner_uid=? AND new_lease=?',
      [intent.read<String>('owner_uid'), intent.read<String>('new_lease')],
    );
    db.notifyUpdates({const TableUpdate('child_cloud_transfer_intent')});
  }

  Future<int> countLocalUserRecords() => countLocalChildUserRecords(db);

  /// Probe: reports whether a remote mirror exists and retires stale local markers. Ownership and
  /// local data can only be changed via the explicit transfer action.
  Future<RestoreChildFromCloudResult> restoreIfRemoteSourceExists({
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    bool includeRecordCount = true,
  }) async {
    // This probe must never transfer ownership or replace local rows implicitly.
    final remoteDb = remote;
    if (remoteDb == null || !remoteDb.canPublish) {
      return const RestoreChildFromCloudResult(
        restored: false,
        restoredRowCount: 0,
      );
    }
    if (!await isCurrentAccount() || remoteDb.currentUid() != childUid) {
      throw StateError('Child account changed before cloud restore');
    }

    final intent = await _readIntent(childUid);
    final identity = await db
        .customSelect(
          'SELECT owner_uid, source_id, device_lease, conflict_state, conflict_remote_source_id FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    final localOwner = identity.readNullable<String>('owner_uid');
    final localSource = identity.read<String>('source_id');
    if (localOwner != null && localOwner != childUid) {
      throw StateError(
        'The local database belongs to a different family account',
      );
    }

    final lease = identity.readNullable<String>('device_lease');
    final marker = identity.readNullable<String>('conflict_remote_source_id');
    Future<void> retirePending(String? remoteSource) async {
      if (localOwner != childUid ||
          marker != 'restore:$localSource' ||
          !await isCurrentAccount() ||
          remoteDb.currentUid() != childUid)
        return;
      // Retire only the exact pending marker after confirmed server evidence.
      // Keep the conflict gate closed; never reactivate implicitly.
      final changed = await db.customUpdate(
        '''
        UPDATE family_sync_identity
        SET conflict_state=?, conflict_remote_source_id=?
        WHERE singleton=1 AND owner_uid=? AND source_id=? AND device_lease IS ?
          AND conflict_remote_source_id=?
        ''',
        variables: [
          Variable(
            remoteSource == localSource ? 'superseded' : 'foreign_source',
          ),
          Variable(remoteSource),
          Variable(childUid),
          Variable(localSource),
          Variable(lease),
          Variable(marker),
        ],
      );
      if (changed > 0)
        db.notifyUpdates({const TableUpdate('family_sync_identity')});
    }

    const server = GetOptions(source: Source.server);
    final account = await remoteDb.firestore
        .doc(familyMembershipPath(childUid))
        .get(server);
    if (account.metadata.isFromCache ||
        account.metadata.hasPendingWrites ||
        !await isCurrentAccount() ||
        remoteDb.currentUid() != childUid) {
      throw StateError('Family account is not confirmed');
    }
    final membership = account.data();
    final familyId = membership?['familyId'];
    if (membership?['role'] != 'child' ||
        familyId is! String ||
        familyId.isEmpty) {
      await retirePending(null);
      await _deleteIntent(intent);
      return const RestoreChildFromCloudResult(
        restored: false,
        restoredRowCount: 0,
      );
    }
    final source = await familyMirrorSource(
      remoteDb.firestore,
      familyId,
    ).get(server);
    if (source.metadata.isFromCache ||
        source.metadata.hasPendingWrites ||
        !await isCurrentAccount() ||
        remoteDb.currentUid() != childUid) {
      throw StateError('Family source is not confirmed');
    }
    final sourceData = source.data();
    final sourceId = sourceData?['sourceId'];
    if (!source.exists) {
      await retirePending(null);
      await _deleteIntent(intent);
      return const RestoreChildFromCloudResult(
        restored: false,
        restoredRowCount: 0,
      );
    }
    if (sourceData?['ownerUid'] != childUid ||
        sourceId is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(sourceId)) {
      throw StateError('Invalid cloud source');
    }
    if (localSource != sourceId) await retirePending(sourceId);
    final grant = await familyPublicationGrant(
      remoteDb.firestore,
      familyId,
      sourceId,
    ).get(server);
    if (grant.metadata.isFromCache ||
        grant.metadata.hasPendingWrites ||
        !grant.exists ||
        !await isCurrentAccount() ||
        remoteDb.currentUid() != childUid) {
      throw StateError('Publication grant is not confirmed');
    }
    final grantData = grant.data()!;
    final phase = grantData['phase'];
    final grantLease = grantData['deviceLease'];
    var sourceSequence = sourceData?['sequence'] as int?;
    Future<int?> probeRecordCount() async {
      if (!includeRecordCount || grantData['consentRevision'] is! int)
        return null;
      int? count;
      try {
        count = await _downloader(remoteDb).countRemoteRecords(
          familyId: familyId,
          sourceId: sourceId,
          isCurrentScope: () async =>
              await isCurrentAccount() && remoteDb.currentUid() == childUid,
        );
      } on FirebaseException {
        // Unknown is never treated as an empty backup. Full restore remains
        // fail-closed on the mandatory server-only download.
      }
      if (count != null) {
        final verifiedSource = await familyMirrorSource(
          remoteDb.firestore,
          familyId,
        ).get(server);
        final verifiedGrant = await familyPublicationGrant(
          remoteDb.firestore,
          familyId,
          sourceId,
        ).get(server);
        if (verifiedSource.metadata.isFromCache ||
            verifiedSource.metadata.hasPendingWrites ||
            verifiedGrant.metadata.isFromCache ||
            verifiedGrant.metadata.hasPendingWrites ||
            verifiedSource.data()?['sourceId'] != sourceId ||
            verifiedSource.data()?['ownerUid'] != childUid ||
            verifiedGrant.data()?['deviceLease'] != grantLease ||
            verifiedGrant.data()?['phase'] != phase ||
            verifiedGrant.data()?['enabled'] != grantData['enabled'] ||
            verifiedGrant.data()?['consentRevision'] !=
                grantData['consentRevision'] ||
            verifiedGrant.data()?['leaseCounter'] !=
                grantData['leaseCounter']) {
          throw StateError('Cloud transfer changed during restore probe');
        }
        // Counts across kinds aren't atomic. On a moving source expose
        // "unknown", never an apparent empty backup.
        // Legacy sequence metadata is only a compatibility check. Current
        // rules keep it at zero; the confirmed freeze and lease fence govern
        // actual snapshot consistency.
        final verifiedSequence = verifiedSource.data()?['sequence'] as int?;
        if (verifiedSequence != sourceSequence) count = null;
        sourceSequence = verifiedSequence;
      }
      if (!await isCurrentAccount() || remoteDb.currentUid() != childUid) {
        throw StateError('Child account changed during restore probe');
      }
      return count;
    }

    if (intent != null) {
      final matchingScope =
          intent.read<String>('family_id') == familyId &&
          intent.read<String>('source_id') == sourceId &&
          intent.read<int>('consent_revision') ==
              grantData['consentRevision'] &&
          (intent.read<int>('grant_enabled') == 1) ==
              (grantData['enabled'] == true);
      final ourFreeze =
          phase == 'transferring' &&
          grantLease == intent.read<String>('new_lease');
      final notYetCommitted =
          grantLease == intent.readNullable<String>('previous_lease') &&
          grantData['leaseCounter'] ==
              intent.readNullable<int>('previous_counter') &&
          phase == intent.readNullable<String>('previous_phase');
      if (matchingScope && (ourFreeze || notYetCommitted)) {
        final count = ourFreeze ? null : await probeRecordCount();
        return RestoreChildFromCloudResult(
          restored: false,
          restoredRowCount: 0,
          sourceId: sourceId,
          familyId: familyId,
          grantEnabled: grantData['enabled'] == true,
          transferPending: true,
          intentPending: true,
          transferPhase: ourFreeze ? 'transferring' : 'prepared',
          deviceLease: intent.read<String>('new_lease'),
          remoteTransferInProgress: phase == 'transferring',
          sourceSequence: sourceSequence,
          remoteRecordCount: count,
        );
      }
      await _deleteIntent(intent);
    }
    // The marker is written in the same transaction as the local import.
    // A matching server lease proves this is our transfer, not a new import.
    if (localOwner == childUid &&
        localSource == sourceId &&
        lease != null &&
        lease == grant.data()?['deviceLease'] &&
        identity.readNullable<String>('conflict_state') == 'foreign_source' &&
        identity.readNullable<String>('conflict_remote_source_id') ==
            'restore:$sourceId' &&
        (phase == 'transferring' || phase == 'active')) {
      return RestoreChildFromCloudResult(
        restored: false,
        restoredRowCount: 0,
        sourceId: sourceId,
        familyId: familyId,
        grantEnabled: grant.data()?['enabled'] == true,
        transferPending: true,
        remoteTransferInProgress: phase == 'transferring',
        transferPhase: phase as String,
        deviceLease: lease,
      );
    }
    if (localSource != sourceId || lease != grant.data()?['deviceLease']) {
      await retirePending(sourceId);
    }
    // An already installed, current mirror needs no replacement.
    if (localOwner == childUid &&
        localSource == sourceId &&
        (marker == null || !marker.startsWith('restore:')) &&
        (lease == grantData['deviceLease'] ||
            (!grantData.containsKey('deviceLease') &&
                identity.readNullable<String>('conflict_state') == null)) &&
        (phase == null || phase == 'active')) {
      return RestoreChildFromCloudResult(
        restored: false,
        restoredRowCount: 0,
        sourceId: sourceId,
        familyId: familyId,
        grantEnabled: grant.data()?['enabled'] == true,
        alreadyInstalled: true,
      );
    }

    final count = await probeRecordCount();
    return RestoreChildFromCloudResult(
      restored: false,
      restoredRowCount: 0,
      remoteRecordCount: count,
      remoteTransferInProgress: phase == 'transferring',
      sourceId: sourceId,
      familyId: familyId,
      grantEnabled: grant.data()?['enabled'] == true,
      consentRevision: grantData['consentRevision'] as int?,
      deviceLease: grantLease as String?,
      leaseCounter: grantData['leaseCounter'] as int?,
      transferPhase: phase as String?,
      sourceSequence: sourceSequence,
    );
  }

  /// Completes a previously imported transfer without replacing local data.
  Future<RestoreChildFromCloudResult> resumePendingTransfer({
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    bool allowReplaceLocalData = false,
  }) async {
    final pending = await restoreIfRemoteSourceExists(
      childUid: childUid,
      isCurrentAccount: isCurrentAccount,
      includeRecordCount: await countLocalUserRecords() > 0,
    );
    return _resumePendingTransfer(
      pending: pending,
      childUid: childUid,
      isCurrentAccount: isCurrentAccount,
      allowReplaceLocalData: allowReplaceLocalData,
    );
  }

  Future<RestoreChildFromCloudResult> _resumePendingTransfer({
    required RestoreChildFromCloudResult pending,
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    required bool allowReplaceLocalData,
  }) async {
    if (!pending.transferPending || remote == null) {
      throw StateError('Cloud transfer changed; check again');
    }
    if (pending.intentPending) {
      var intent = await _readIntent(childUid);
      if (intent == null ||
          intent.read<String>('new_lease') != pending.deviceLease) {
        throw StateError('Restore intent changed; check again');
      }
      if (allowReplaceLocalData && intent.read<int>('replace_local') == 0) {
        await db.transaction(() async {
          if (!await isCurrentAccount() || remote!.currentUid() != childUid) {
            throw StateError('Child account changed before confirmation');
          }
          final changed = await db.customUpdate(
            'UPDATE child_cloud_transfer_intent SET replace_local=1 WHERE owner_uid=? AND new_lease=?',
            variables: [Variable(childUid), Variable(pending.deviceLease!)],
          );
          if (changed != 1)
            throw StateError('Restore intent changed; check again');
        });
        db.notifyUpdates({const TableUpdate('child_cloud_transfer_intent')});
        intent = await _readIntent(childUid);
        if (intent == null ||
            intent.read<String>('new_lease') != pending.deviceLease) {
          throw StateError('Restore intent changed; check again');
        }
      }
      return _continueIntent(
        remoteDb: remote!,
        intent: intent,
        childUid: childUid,
        isCurrentAccount: isCurrentAccount,
        alreadyFrozen: pending.transferPhase == 'transferring',
        expectedSourceSequence: pending.sourceSequence,
        advisoryRecordCount: pending.remoteRecordCount,
      );
    }
    if (pending.transferPhase == 'transferring') {
      await remote!.finishCloudRestore(
        ownerUid: childUid,
        familyId: pending.familyId!,
        sourceId: pending.sourceId!,
        deviceLease: pending.deviceLease!,
        permitted: () async =>
            await isCurrentAccount() && remote!.currentUid() == childUid,
      );
    }
    if (!await isCurrentAccount() || remote!.currentUid() != childUid) {
      throw StateError('Child account changed after cloud restore');
    }
    await db.customStatement(
      '''
      UPDATE family_sync_identity SET conflict_state=NULL, conflict_remote_source_id=NULL
      WHERE singleton=1 AND owner_uid=? AND source_id=? AND device_lease=?
        AND conflict_state='foreign_source' AND conflict_remote_source_id=?
    ''',
      [
        childUid,
        pending.sourceId,
        pending.deviceLease,
        'restore:${pending.sourceId}',
      ],
    );
    db.notifyUpdates({const TableUpdate('family_sync_identity')});
    await requestFamilyMirrorSync(db);
    return RestoreChildFromCloudResult(
      restored: true,
      restoredRowCount: 0,
      sourceId: pending.sourceId,
      familyId: pending.familyId,
      grantEnabled: pending.grantEnabled,
    );
  }

  /// Explicit transfer action when UI already detected `foreignSource`.
  Future<RestoreChildFromCloudResult> transferToThisPhone({
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    bool allowReplaceLocalData = false,
  }) async {
    final remoteDb = remote;
    if (remoteDb == null || !remoteDb.canPublish) {
      throw StateError('Family cloud restore is unavailable');
    }
    if (!await isCurrentAccount() || remoteDb.currentUid() != childUid) {
      throw StateError('Child account changed before cloud restore');
    }
    final pending = await restoreIfRemoteSourceExists(
      childUid: childUid,
      isCurrentAccount: isCurrentAccount,
      includeRecordCount: await countLocalUserRecords() > 0,
    );
    if (pending.transferPending) {
      return _resumePendingTransfer(
        pending: pending,
        childUid: childUid,
        isCurrentAccount: isCurrentAccount,
        allowReplaceLocalData: allowReplaceLocalData,
      );
    }
    await ensureNoPendingLocalRestoreOperations(db);
    final identity = await db
        .customSelect(
          'SELECT owner_uid FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    final localOwner = identity.readNullable<String>('owner_uid');
    if (localOwner != null && localOwner != childUid) {
      throw StateError('The local database belongs to a different account');
    }
    if (!allowReplaceLocalData && await countLocalUserRecords() > 0) {
      throw StateError('Replacing local data requires explicit confirmation');
    }
    if (pending.sourceId == null ||
        pending.familyId == null ||
        pending.consentRevision == null ||
        pending.consentRevision! < 1 ||
        pending.grantEnabled == null ||
        pending.alreadyInstalled) {
      throw StateError('No transferable remote child source found in cloud');
    }
    return _prepareTransfer(
      remoteDb: remoteDb,
      metadata: pending,
      childUid: childUid,
      isCurrentAccount: isCurrentAccount,
      allowReplaceLocalData: allowReplaceLocalData,
    );
  }

  Future<RestoreChildFromCloudResult> _prepareTransfer({
    required FirestoreRemoteDatabase remoteDb,
    required RestoreChildFromCloudResult metadata,
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    required bool allowReplaceLocalData,
  }) async {
    final newDeviceLease = _generateHex16Bytes();

    // The intent itself does not require a backup yet. The current backup
    // is made once, immediately before attempting the remote freeze.
    final intent = await db.transaction(() async {
      if (!await isCurrentAccount() || remoteDb.currentUid() != childUid) {
        throw StateError('Child account changed before backup');
      }
      final localCount = await countLocalUserRecords();
      if (localCount > 0 && metadata.remoteRecordCount == 0) {
        throw StateError('Empty cloud copy cannot replace local data');
      }
      if (localCount > 0 && metadata.remoteRecordCount == null) {
        throw StateError('Cloud copy count not confirmed; check again');
      }
      final localOwner =
          (await db
                  .customSelect(
                    'SELECT owner_uid FROM family_sync_identity WHERE singleton=1',
                  )
                  .getSingle())
              .readNullable<String>('owner_uid');
      if (localOwner != null && localOwner != childUid) {
        throw StateError('Local database belongs to another account');
      }
      if (!allowReplaceLocalData && localCount > 0) {
        throw StateError('Local data changed before restore');
      }
      final resetTable = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='child_cloud_reset_intent'",
          )
          .getSingleOrNull();
      if (resetTable != null &&
          await db
                  .customSelect(
                    'SELECT owner_uid FROM child_cloud_reset_intent WHERE owner_uid=?',
                    variables: [Variable(childUid)],
                  )
                  .getSingleOrNull() !=
              null) {
        throw StateError('Cloud reset needs to be completed first');
      }
      await _ensureIntentTable();
      await db.customStatement(
        'INSERT OR IGNORE INTO child_cloud_transfer_intent VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          childUid,
          metadata.familyId!,
          metadata.sourceId!,
          newDeviceLease,
          metadata.deviceLease,
          metadata.leaseCounter,
          metadata.transferPhase,
          metadata.consentRevision!,
          metadata.grantEnabled! ? 1 : 0,
          allowReplaceLocalData ? 1 : 0,
          null,
        ],
      );
      final stored = await _readIntent(childUid);
      if (stored == null ||
          stored.read<String>('new_lease') != newDeviceLease) {
        throw StateError('Another restore intent is already pending');
      }
      await TypedFamilyMirrorStore(db).recordConflictState(
        ownerUid: childUid,
        state: 'foreign_source',
        remoteSourceId: metadata.sourceId!,
      );
      return stored;
    });
    db.notifyUpdates({const TableUpdate('child_cloud_transfer_intent')});

    return _continueIntent(
      remoteDb: remoteDb,
      intent: intent,
      childUid: childUid,
      isCurrentAccount: isCurrentAccount,
      alreadyFrozen: false,
      expectedSourceSequence: metadata.sourceSequence,
      advisoryRecordCount: metadata.remoteRecordCount,
    );
  }

  Future<RestoreChildFromCloudResult> _continueIntent({
    required FirestoreRemoteDatabase remoteDb,
    required QueryRow intent,
    required String childUid,
    required Future<bool> Function() isCurrentAccount,
    required bool alreadyFrozen,
    int? expectedSourceSequence,
    int? advisoryRecordCount,
  }) async {
    final newDeviceLease = intent.read<String>('new_lease');
    final familyId = intent.read<String>('family_id');
    final sourceId = intent.read<String>('source_id');
    final consentRevision = intent.read<int>('consent_revision');
    final grantEnabled = intent.read<int>('grant_enabled') == 1;
    final allowReplaceLocalData = intent.read<int>('replace_local') == 1;
    Future<bool> current() async =>
        await isCurrentAccount() && remoteDb.currentUid() == childUid;

    var backupPath = intent.readNullable<String>('backup_path');
    if (!alreadyFrozen) {
      // The intent and confirmed metadata fence the source. Never download a
      // live, moving mirror just for preflight: the frozen copy is authoritative.
      await db.transaction(() async {
        final activeIntent = await _readIntent(childUid);
        if (activeIntent?.read<String>('new_lease') != newDeviceLease ||
            !await current()) {
          throw StateError('Restore intent changed');
        }
        await ensureNoPendingLocalRestoreOperations(db);
        final localCount = await countLocalUserRecords();
        if (localCount > 0 && advisoryRecordCount == 0) {
          throw StateError('Empty cloud copy cannot replace local data');
        }
        if (localCount > 0 && advisoryRecordCount == null) {
          throw StateError('Cloud copy count not confirmed; check again');
        }
        if (localCount > 0 && !allowReplaceLocalData) {
          throw StateError(
            'Replacing local data requires explicit confirmation',
          );
        }
        final localOwner =
            (await db
                    .customSelect(
                      'SELECT owner_uid FROM family_sync_identity WHERE singleton=1',
                    )
                    .getSingle())
                .readNullable<String>('owner_uid');
        if (localOwner != null && localOwner != childUid) {
          throw StateError('Local database belongs to another account');
        }
        backupPath = await writeChildRestoreBackup(
          db,
          backupDirectoryProvider: backupDirectoryProvider,
          previousBackupFilePath: backupPath,
        );
        await db.customStatement(
          'UPDATE child_cloud_transfer_intent SET backup_path=? WHERE owner_uid=? AND new_lease=?',
          [backupPath, childUid, newDeviceLease],
        );
      });
      await remoteDb.takeoverSource(
        ownerUid: childUid,
        sourceId: sourceId,
        newDeviceLease: newDeviceLease,
        expectedConsentRevision: consentRevision,
        expectedGrantEnabled: grantEnabled,
        expectedFamilyId: familyId,
        checkPreviousGrant: true,
        expectedPreviousDeviceLease: intent.readNullable<String>(
          'previous_lease',
        ),
        expectedPreviousLeaseCounter: intent.readNullable<int>(
          'previous_counter',
        ),
        expectedPreviousPhase: intent.readNullable<String>('previous_phase'),
        expectedSourceSequence: expectedSourceSequence,
        permitted: current,
      );
    }

    // Exactly one full download, after the server confirms the freeze.
    // Import rehearses the snapshot in memory and validates local replacement
    // before any destructive SQLite statement.
    final frozenSnapshot = await _downloader(remoteDb)
        .downloadIfRemoteSourceExists(
          childUid: childUid,
          expectedTransferLease: newDeviceLease,
          isCurrentScope: () async =>
              await isCurrentAccount() && remoteDb.currentUid() == childUid,
        );
    if (frozenSnapshot == null ||
        frozenSnapshot.ownerUid != childUid ||
        frozenSnapshot.deviceLease != newDeviceLease ||
        frozenSnapshot.transferPhase != 'transferring' ||
        frozenSnapshot.familyId != familyId ||
        frozenSnapshot.sourceId != sourceId ||
        frozenSnapshot.consentRevision != consentRevision ||
        frozenSnapshot.grantEnabled != grantEnabled) {
      throw StateError('Frozen restore snapshot changed');
    }

    // The importer owns its transaction, including the durable transfer marker.
    // SQLite ignores PRAGMA foreign_keys changes inside an outer transaction.
    final imported = await importChildMirrorRestore(
      db,
      snapshot: frozenSnapshot,
      targetDeviceLease: newDeviceLease,
      targetConsentRevision: consentRevision,
      targetEnabled: frozenSnapshot.grantEnabled,
      transferPending: true,
      targetExecutorAssignment: frozenSnapshot.executorAssignment,
      previousBackupFilePath: backupPath,
      backupDirectoryProvider: backupDirectoryProvider,
      allowReplaceLocalData: allowReplaceLocalData,
      beforeReplaceLocalData: () async {
        final active = await _readIntent(childUid);
        if (active?.read<String>('new_lease') != newDeviceLease) {
          throw StateError('Restore intent changed before import');
        }
      },
      beforeCommit: () async {
        // A reset or takeover on another phone during local staging must
        // roll back the replacement rather than install an obsolete source.
        const server = GetOptions(source: Source.server);
        final verified = await Future.wait([
          familyMirrorSource(remoteDb.firestore, familyId).get(server),
          familyPublicationGrant(
            remoteDb.firestore,
            familyId,
            sourceId,
          ).get(server),
        ]).timeout(const Duration(seconds: 5));
        final source = verified[0];
        final grant = verified[1];
        if (source.metadata.isFromCache ||
            source.metadata.hasPendingWrites ||
            grant.metadata.isFromCache ||
            grant.metadata.hasPendingWrites ||
            source.data()?['ownerUid'] != childUid ||
            source.data()?['sourceId'] != sourceId ||
            source.data()?['sequence'] != frozenSnapshot.sourceSequence ||
            grant.data()?['leaseCounter'] != frozenSnapshot.leaseCounter ||
            grant.data()?['executorAssignment'] !=
                frozenSnapshot.executorAssignment ||
            grant.data()?['deviceLease'] != newDeviceLease ||
            grant.data()?['phase'] != 'transferring' ||
            grant.data()?['consentRevision'] != consentRevision ||
            grant.data()?['enabled'] != grantEnabled ||
            !await current()) {
          throw StateError('Cloud transfer changed before local commit');
        }
      },
      isCurrentAccount: current,
    );

    await remoteDb.finishCloudRestore(
      ownerUid: childUid,
      familyId: familyId,
      sourceId: frozenSnapshot.sourceId,
      deviceLease: newDeviceLease,
      permitted: () async =>
          await isCurrentAccount() && remoteDb.currentUid() == childUid,
    );
    if (!await current())
      throw StateError('Child account changed after restore');
    await db.customStatement(
      '''
      UPDATE family_sync_identity SET conflict_state=NULL, conflict_remote_source_id=NULL
      WHERE singleton=1 AND owner_uid=? AND source_id=? AND device_lease=?
        AND conflict_state='foreign_source' AND conflict_remote_source_id=?
    ''',
      [
        childUid,
        frozenSnapshot.sourceId,
        newDeviceLease,
        'restore:${frozenSnapshot.sourceId}',
      ],
    );
    db.notifyUpdates({const TableUpdate('family_sync_identity')});
    await requestFamilyMirrorSync(db);

    return RestoreChildFromCloudResult(
      restored: true,
      restoredRowCount: imported.restoredRowCount,
      sourceId: sourceId,
      familyId: familyId,
      backupFilePath: imported.backupFilePath,
      grantEnabled: frozenSnapshot.grantEnabled,
    );
  }

  static String _generateHex16Bytes() {
    final random = Random.secure();
    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
