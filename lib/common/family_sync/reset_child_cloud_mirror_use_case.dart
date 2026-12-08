import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../core/drift/providers/database_provider.dart';
import 'remote_database_provider.dart';
import 'request_family_mirror_sync.dart';

final resetChildCloudMirrorUseCaseProvider =
    Provider<ResetChildCloudMirrorUseCase>((ref) {
      return ResetChildCloudMirrorUseCase(
        db: ref.watch(databaseProvider),
        remote: ref.watch(
          remoteDatabaseProvider(ref.watch(remoteDatabaseConfigProvider)),
        ),
      );
    });

class ResetChildCloudMirrorResult {
  const ResetChildCloudMirrorResult({
    required this.sourceId,
    required this.familyId,
    required this.grantEnabled,
  });

  final String sourceId;
  final String familyId;
  final bool grantEnabled;
}

/// Explicitly retires the cloud generation, never deleting local user rows.
class ResetChildCloudMirrorUseCase {
  const ResetChildCloudMirrorUseCase({required this.db, required this.remote});

  final DatabaseImpl db;
  final FirestoreRemoteDatabase? remote;

  // Durable before the network transaction: if the app exits after the
  // server commit, the same IDs can be retried instead of retiring it again.
  static const _intentColumns = '''
      owner_uid TEXT PRIMARY KEY NOT NULL,
      old_remote_source TEXT NOT NULL, new_source TEXT NOT NULL,
      new_lease TEXT NOT NULL, local_source TEXT NOT NULL, local_owner TEXT,
      local_revision INTEGER NOT NULL, local_enabled INTEGER NOT NULL,
      local_lease TEXT
  ''';

  Future<void> _ensureIntentTable() => db.transaction(() async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS child_cloud_reset_intent ($_intentColumns)',
    );
    final columns = await db
        .customSelect('PRAGMA table_info(child_cloud_reset_intent)')
        .get();
    if (columns.any((row) => row.read<String>('name') == 'singleton')) {
      // Preserve any interrupted reset from the previous singleton schema.
      await db.customStatement(
        'CREATE TABLE child_cloud_reset_intent_v2 ($_intentColumns)',
      );
      await db.customStatement('''
        INSERT INTO child_cloud_reset_intent_v2
        SELECT owner_uid, old_remote_source, new_source, new_lease,
          local_source, local_owner, local_revision, local_enabled, local_lease
        FROM child_cloud_reset_intent
      ''');
      await db.customStatement('DROP TABLE child_cloud_reset_intent');
      await db.customStatement(
        'ALTER TABLE child_cloud_reset_intent_v2 RENAME TO child_cloud_reset_intent',
      );
    }
  });

  Future<String?> pendingRemoteSourceId(String childUid) async {
    await _ensureIntentTable();
    final row = await db
        .customSelect(
          'SELECT old_remote_source FROM child_cloud_reset_intent WHERE owner_uid=?',
          variables: [Variable(childUid)],
        )
        .getSingleOrNull();
    return row?.read<String>('old_remote_source');
  }

  Future<ResetChildCloudMirrorResult> reset({
    required String childUid,
    required String expectedRemoteSourceId,
    required bool confirmed,
    required Future<bool> Function() isCurrentAccount,
  }) async {
    final remoteDb = remote;
    if (!confirmed ||
        remoteDb == null ||
        !remoteDb.canPublish ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(expectedRemoteSourceId)) {
      throw StateError(
        'Cloud reset was not explicitly confirmed or unavailable',
      );
    }
    Future<bool> current() async =>
        remoteDb.currentUid() == childUid &&
        await isCurrentAccount() &&
        remoteDb.currentUid() == childUid;
    if (!await current()) throw StateError('Child account changed');
    final intent = await db.transaction(() async {
      await _ensureIntentTable();
      final transferTable = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='child_cloud_transfer_intent'",
          )
          .getSingleOrNull();
      if (transferTable != null &&
          await db
                  .customSelect(
                    'SELECT owner_uid FROM child_cloud_transfer_intent WHERE owner_uid=?',
                    variables: [Variable(childUid)],
                  )
                  .getSingleOrNull() !=
              null) {
        throw StateError('Cloud transfer needs to be completed first');
      }
      final identity = await db
          .customSelect('SELECT * FROM family_sync_identity WHERE singleton=1')
          .getSingle();
      final owner = identity.readNullable<String>('owner_uid');
      if (owner != null && owner != childUid) {
        throw StateError('Local database belongs to another account');
      }
      if (identity
              .readNullable<String>('conflict_remote_source_id')
              ?.startsWith('restore:') ==
          true) {
        throw StateError('Cloud transfer needs to be completed first');
      }
      await db.customStatement(
        '''
        INSERT OR IGNORE INTO child_cloud_reset_intent(
          owner_uid, old_remote_source, new_source, new_lease,
          local_source, local_owner, local_revision, local_enabled, local_lease
        ) VALUES (?, ?, lower(hex(randomblob(16))), lower(hex(randomblob(16))), ?, ?, ?, ?, ?)
      ''',
        [
          childUid,
          expectedRemoteSourceId,
          identity.read<String>('source_id'),
          owner,
          identity.read<int>('enabled_revision'),
          identity.read<int>('enabled'),
          identity.readNullable<String>('device_lease'),
        ],
      );
      final row = await db
          .customSelect(
            'SELECT * FROM child_cloud_reset_intent WHERE owner_uid=?',
            variables: [Variable(childUid)],
          )
          .getSingle();
      if (row.read<String>('owner_uid') != childUid ||
          row.read<String>('old_remote_source') != expectedRemoteSourceId) {
        throw StateError('Pending reset or local consent changed');
      }
      return (row: row, allowRotation: _matches(row, identity));
    });
    final row = intent.row;
    final newSource = row.read<String>('new_source');
    final newLease = row.read<String>('new_lease');
    Future<void> clearIntent() => db.customStatement(
      'DELETE FROM child_cloud_reset_intent WHERE owner_uid=? AND new_source=? AND new_lease=?',
      [childUid, newSource, newLease],
    );
    late final ({String familyId, int consentRevision, bool enabled}) outcome;
    try {
      outcome = await remoteDb.resetSource(
        ownerUid: childUid,
        expectedSourceId: expectedRemoteSourceId,
        replacementSourceId: newSource,
        deviceLease: newLease,
        permitted: current,
        allowRotation: intent.allowRotation,
      );
    } on CloudResetNeedsConfirmation {
      // A confirmed stale operation must not trap the UI in resume-only mode.
      if (await current()) await clearIntent();
      rethrow;
    }
    final installedEnabled = await db.transaction<bool?>(() async {
      final identity = await db
          .customSelect('SELECT * FROM family_sync_identity WHERE singleton=1')
          .getSingle();
      if (!await current()) {
        throw StateError('Local account changed during cloud reset');
      }
      if (!_sameIdentity(row, identity)) {
        // The remote result is known, but the local identity has moved.
        // Never replace it; let a fresh cloud inspection present the options.
        await clearIntent();
        return null;
      }
      final localEnabled = identity.read<int>('enabled') == 1;
      final localRevision = identity.read<int>('enabled_revision');
      // Also retain an explicit local consent revision that was ahead of the
      // old grant before the reset began (e.g. an offline revocation).
      final preserveLocalConsent =
          !_matches(row, identity) ||
          (identity.readNullable<String>('owner_uid') == childUid &&
              identity.read<String>('source_id') == expectedRemoteSourceId &&
              localRevision > outcome.consentRevision);
      final enabled = preserveLocalConsent ? localEnabled : outcome.enabled;
      final revision = preserveLocalConsent
          ? (localRevision > outcome.consentRevision
                ? localRevision
                : outcome.consentRevision + 1)
          : outcome.consentRevision;
      // Only mirror metadata is retired. The next preparation reseeds the
      // queue from current domain tables, not from old-generation tombstones.
      for (final table in [
        'typed_family_mirror_changes',
        'typed_family_mirror_document_key',
        'typed_family_mirror_generation',
        'typed_family_mirror_pending_closure',
      ]) {
        await db.customStatement('DELETE FROM "$table"');
      }
      await db.customStatement(
        '''
        UPDATE family_sync_identity SET owner_uid=?, source_id=?, device_lease=?,
          enabled=?, enabled_revision=?, conflict_state=NULL, conflict_remote_source_id=NULL
        WHERE singleton=1
      ''',
        [childUid, newSource, newLease, enabled ? 1 : 0, revision],
      );
      await db.customStatement(
        '''
        INSERT OR REPLACE INTO typed_family_mirror_destination(singleton, family_id) VALUES (1, ?)
      ''',
        [outcome.familyId],
      );
      await db.customStatement('''
        INSERT INTO family_mirror_transport_mode(singleton, typed) VALUES (1, 1)
        ON CONFLICT(singleton) DO UPDATE SET typed=1
      ''');
      await retireLegacyMirrorCapture(db);
      await db.customStatement('DROP TABLE IF EXISTS family_sync_outbox');
      if (!enabled && outcome.enabled) {
        // Carry a local revocation onto the new generation, not the retired one.
        await db.customStatement(
          'INSERT INTO typed_family_mirror_pending_closure(owner_uid, source_id, consent_revision) VALUES (?, ?, ?)',
          [childUid, newSource, revision],
        );
      }
      await clearIntent();
      return enabled;
    });
    if (installedEnabled == null) throw CloudResetNeedsConfirmation();
    db.notifyUpdates({const TableUpdate('family_sync_identity')});
    await requestFamilyMirrorSync(db, cancelPendingRun: !installedEnabled);
    return ResetChildCloudMirrorResult(
      sourceId: newSource,
      familyId: outcome.familyId,
      grantEnabled: installedEnabled,
    );
  }

  bool _sameIdentity(QueryRow intent, QueryRow identity) =>
      intent.read<String>('local_source') ==
          identity.read<String>('source_id') &&
      intent.readNullable<String>('local_owner') ==
          identity.readNullable<String>('owner_uid') &&
      intent.readNullable<String>('local_lease') ==
          identity.readNullable<String>('device_lease');

  bool _matches(QueryRow intent, QueryRow identity) =>
      _sameIdentity(intent, identity) &&
      intent.read<int>('local_revision') ==
          identity.read<int>('enabled_revision') &&
      intent.read<int>('local_enabled') == identity.read<int>('enabled');
}
