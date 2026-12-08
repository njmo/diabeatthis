import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../common/family_sync/family_mirror_integration.dart';
import 'family_mirror_projection_sql.dart';
import 'family_mirror_transport_mode.dart';
import 'install_typed_family_mirror.dart';

class TypedFamilyMirrorScope {
  const TypedFamilyMirrorScope({
    required this.ownerUid,
    required this.sourceId,
    required this.consentRevision,
    this.familyId,
    this.executorAssignment,
    this.deviceLease,
  });

  final String ownerUid;
  final String sourceId;
  final int consentRevision;
  final String? familyId;
  final int? executorAssignment;
  final String? deviceLease;

  List<Variable> get _variables => [
    Variable(ownerUid),
    Variable(sourceId),
    Variable(consentRevision),
  ];

  List<Variable> get _publicationVariables => [
    ..._variables,
    Variable(familyId),
    Variable(deviceLease),
  ];
}

class TypedFamilyMirrorChange {
  const TypedFamilyMirrorChange({
    required this.kind,
    required this.id,
    required this.token,
    required this.payload,
    this.mirrorId,
  });

  final String kind;
  final String id;
  final String token;
  final String? mirrorId;
  final Map<String, dynamic>? payload;

  bool get deleted => payload == null;
}

/// Tracks the currently bound child source and its single family mirror target.
/// Installing capture is safe during legacy publication. Opening pending
/// activates the new generation and resets exported flags, so keep pending
/// and ACK in isolated tests until the legacy publisher is retired.
/// Callers must serialize transport and await a server commit before ACK.
class TypedFamilyMirrorStore {
  const TypedFamilyMirrorStore(this.db);

  static final _integrations = {
    for (final integration in familyMirrorIntegrations)
      integration.kind: integration,
  };

  static final _kindPlaceholders = List.filled(
    _integrations.length,
    '?',
  ).join(',');
  final GeneratedDatabase db;

  Future<bool> bindPublicationFamily(
    TypedFamilyMirrorScope scope,
    String familyId,
  ) => db.transaction(() async {
    if (!await matchesConsent(scope, enabled: true)) return false;
    final current = await db
        .customSelect(
          'SELECT family_id FROM typed_family_mirror_destination WHERE singleton=1',
        )
        .getSingleOrNull();
    if (current?.read<String>('family_id') == familyId) return true;
    await db.customStatement(
      'DELETE FROM typed_family_mirror_generation WHERE singleton=1',
    );
    await db.customStatement(
      '''
      INSERT INTO typed_family_mirror_destination(singleton, family_id) VALUES(1, ?)
      ON CONFLICT(singleton) DO UPDATE SET family_id=excluded.family_id
      ''',
      [familyId],
    );
    return true;
  });

  Future<bool> activateTransport(
    TypedFamilyMirrorScope scope, {
    required bool Function() isCurrentAccount,
  }) => db.transaction(() async {
    final current = await readScope(scope.ownerUid);
    if (!isCurrentAccount() ||
        current?.sourceId != scope.sourceId ||
        current?.consentRevision != scope.consentRevision ||
        current?.deviceLease != scope.deviceLease ||
        (await readConflictState(scope.ownerUid)).state != null) {
      return false;
    }
    if (await usesTypedFamilyMirror(db)) return true;
    await db.customStatement('''
      INSERT INTO family_mirror_transport_mode(singleton, typed) VALUES (1, 1)
      ON CONFLICT(singleton) DO UPDATE SET typed=excluded.typed
      ''');
    await retireLegacyMirrorCapture(db);
    await db.customStatement('DROP TABLE IF EXISTS family_sync_outbox');
    return true;
  });

  Future<void> disableSharing(
    String ownerUid, {
    String? expectedSource,
    int? expectedRevision,
  }) async {
    final committed = await db.transaction(() async {
      final changed = await db.customUpdate(
        '''
      UPDATE family_sync_identity SET enabled=0, enabled_revision=enabled_revision+1
      WHERE singleton=1 AND enabled=1 AND (owner_uid IS NULL OR owner_uid=?)
        AND (? IS NULL OR (source_id=? AND owner_uid=?))
        AND (? IS NULL OR enabled_revision=?)
      ''',
        variables: [
          Variable(ownerUid),
          Variable(expectedSource),
          Variable(expectedSource),
          Variable(ownerUid),
          Variable(expectedRevision),
          Variable(expectedRevision),
        ],
      );
      if (changed == 0) return false;
      await db.customStatement(
        '''
      INSERT INTO typed_family_mirror_pending_closure(owner_uid, source_id, consent_revision)
      SELECT owner_uid, source_id, enabled_revision FROM family_sync_identity
      WHERE singleton=1 AND owner_uid=? AND conflict_state IS NULL AND EXISTS (
        SELECT 1 FROM family_mirror_transport_mode WHERE singleton=1 AND typed=1
      )
      ON CONFLICT(owner_uid, source_id) DO UPDATE SET consent_revision=excluded.consent_revision
      ''',
        [ownerUid],
      );
      await db.customStatement(
        '''
      DELETE FROM typed_family_mirror_pending_closure
      WHERE owner_uid=? AND source_id IN (
        SELECT source_id FROM family_sync_identity WHERE singleton=1
          AND owner_uid=? AND enabled=0 AND conflict_state IN ('foreign_source','superseded')
          AND COALESCE(conflict_remote_source_id, '') NOT LIKE 'restore:%'
      )
      ''',
        [ownerUid, ownerUid],
      );
      await _clearConflictState(ownerUid);
      return true;
    });
    if (committed)
      db.notifyUpdates({const TableUpdate('family_sync_identity')});
  }

  /// Retired scopes cannot close someone else's active server grant. Once
  /// the server has confirmed retirement, retire only this local closure.
  Future<void> settleRetiredClosure(TypedFamilyMirrorScope scope) =>
      db.transaction(() async {
        if (!await matchesConsent(scope, enabled: false)) return;
        await confirmClosure(scope);
        await clearConflictState(scope.ownerUid);
      });

  Future<bool> hasPendingClosure(String ownerUid) async =>
      await db
          .customSelect(
            '''
        SELECT 1 FROM typed_family_mirror_pending_closure AS closure
        JOIN family_sync_identity AS identity USING(owner_uid, source_id)
        WHERE identity.singleton=1 AND closure.owner_uid=?
        ''',
            variables: [Variable(ownerUid)],
          )
          .getSingleOrNull() !=
      null;

  Future<bool> matchesConsent(
    TypedFamilyMirrorScope scope, {
    required bool enabled,
  }) async =>
      await db
          .customSelect(
            '''
        SELECT 1 FROM family_sync_identity
        WHERE singleton=1 AND owner_uid=? AND source_id=?
          AND enabled_revision=? AND enabled=? AND device_lease IS ?
        ''',
            variables: [
              ...scope._variables,
              Variable(enabled ? 1 : 0),
              Variable(scope.deviceLease),
            ],
          )
          .getSingleOrNull() !=
      null;

  Future<void> confirmClosure(TypedFamilyMirrorScope scope) =>
      db.customStatement(
        '''
    DELETE FROM typed_family_mirror_pending_closure
    WHERE owner_uid=? AND source_id=? AND consent_revision<=?
    ''',
        [scope.ownerUid, scope.sourceId, scope.consentRevision],
      );

  /// Allocate a successor before touching the queue. Previous executors can
  /// still finish an already-dispatched request, but lose local eligibility.
  Future<int> assignExecutor() => db.transaction(() async {
    await db.customStatement('''
      INSERT INTO typed_family_mirror_executor(singleton, assignment) VALUES(1, 1)
      ON CONFLICT(singleton) DO UPDATE SET assignment=assignment+1
      ''');
    return (await db.customSelect('''
      SELECT assignment FROM typed_family_mirror_executor WHERE singleton=1
      ''').getSingle()).read<int>('assignment');
  });

  Future<bool> isExecutor(int assignment) async =>
      await db
          .customSelect(
            '''
        SELECT 1 FROM typed_family_mirror_executor WHERE singleton=1 AND assignment=?
        ''',
            variables: [Variable(assignment)],
          )
          .getSingleOrNull() !=
      null;

  /// Read the durable identity on each connection. Closing a previous grant
  /// also needs the revision after the user has disabled sharing.
  Future<TypedFamilyMirrorScope?> readScope(
    String ownerUid, {
    bool includeDisabled = false,
    int? executorAssignment,
  }) async {
    final row = await db
        .customSelect(
          '''
      SELECT source_id, enabled_revision, device_lease,
        (SELECT family_id FROM typed_family_mirror_destination WHERE singleton=1) AS family_id
      FROM family_sync_identity
      WHERE singleton=1 AND owner_uid=? AND (enabled=1 OR ?)
      ''',
          variables: [Variable(ownerUid), Variable(includeDisabled)],
        )
        .getSingleOrNull();
    if (row == null) return null;
    return TypedFamilyMirrorScope(
      ownerUid: ownerUid,
      sourceId: row.read<String>('source_id'),
      consentRevision: row.read<int>('enabled_revision'),
      familyId: row.readNullable<String>('family_id'),
      executorAssignment: executorAssignment,
      deviceLease: row.readNullable<String>('device_lease'),
    );
  }

  Future<bool> hasPendingCloudReset(String uid) =>
      _hasPendingIntent('child_cloud_reset_intent', uid);

  Future<bool> hasPendingCloudTransfer(String uid) =>
      _hasPendingIntent('child_cloud_transfer_intent', uid);

  Future<bool> _hasPendingIntent(String name, String uid) async {
    final table = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          variables: [Variable(name)],
        )
        .getSingleOrNull();
    if (table == null) return false;
    return await db
            .customSelect(
              'SELECT owner_uid FROM $name WHERE owner_uid=?',
              variables: [Variable(uid)],
            )
            .getSingleOrNull() !=
        null;
  }

  /// Raise the local executor floor after a server-confirmed grant adoption.
  /// Never overwrite an assignment another runtime has already claimed.
  Future<int?> alignExecutor(
    TypedFamilyMirrorScope scope,
    int expected,
    int minimum,
  ) => db.transaction(() async {
    if (!await matchesConsent(scope, enabled: true) ||
        !await isExecutor(expected))
      return null;
    if (minimum <= expected) return expected;
    await db.customStatement(
      'UPDATE typed_family_mirror_executor SET assignment=? WHERE singleton=1 AND assignment=?',
      [minimum, expected],
    );
    return await isExecutor(minimum) ? minimum : null;
  });

  Future<String?> ensureActiveDeviceLease(TypedFamilyMirrorScope scope) =>
      db.transaction(() async {
        if (!await matchesConsent(scope, enabled: true) ||
            await hasPendingCloudTransfer(scope.ownerUid))
          return null;
        return ensureDeviceLease();
      });

  Future<String> ensureDeviceLease() {
    return db.transaction(() async {
      final row = await db
          .customSelect(
            'SELECT device_lease FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      final existing = row.readNullable<String>('device_lease');
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }
      await db.customUpdate('''
        UPDATE family_sync_identity
        SET device_lease = lower(hex(randomblob(16)))
        WHERE singleton=1 AND (device_lease IS NULL OR device_lease = '')
        ''');
      final updated = await db
          .customSelect(
            'SELECT device_lease FROM family_sync_identity WHERE singleton=1',
          )
          .getSingle();
      return updated.read<String>('device_lease');
    });
  }

  Future<void> recordConflictState({
    required String ownerUid,
    required String state,
    String? remoteSourceId,
  }) async {
    final changed = await db.customUpdate(
      '''
      UPDATE family_sync_identity
      SET conflict_state = ?, conflict_remote_source_id = ?
      WHERE singleton=1 AND owner_uid=?
        AND COALESCE(conflict_remote_source_id, '') NOT LIKE 'restore:%'
        AND enabled=1
        AND (conflict_state IS NOT ? OR conflict_remote_source_id IS NOT ?)
      ''',
      variables: [
        Variable(state),
        Variable(remoteSourceId),
        Variable(ownerUid),
        Variable(state),
        Variable(remoteSourceId),
      ],
    );
    if (changed > 0)
      db.notifyUpdates({const TableUpdate('family_sync_identity')});
  }

  Future<void> clearConflictState(String ownerUid) async {
    final changed = await _clearConflictState(ownerUid);
    if (changed > 0)
      db.notifyUpdates({const TableUpdate('family_sync_identity')});
  }

  Future<int> _clearConflictState(String ownerUid) => db.customUpdate(
    '''
      UPDATE family_sync_identity
      SET conflict_state = NULL, conflict_remote_source_id = NULL
      WHERE singleton=1 AND owner_uid=?
        AND COALESCE(conflict_remote_source_id, '') NOT LIKE 'restore:%'
        AND (conflict_state IS NOT NULL OR conflict_remote_source_id IS NOT NULL)
      ''',
    variables: [Variable(ownerUid)],
  );

  Future<({String? state, String? remoteSourceId})> readConflictState(
    String ownerUid,
  ) async {
    final row = await db
        .customSelect(
          '''
      SELECT conflict_state, conflict_remote_source_id
      FROM family_sync_identity
      WHERE singleton=1 AND owner_uid=?
      ''',
          variables: [Variable(ownerUid)],
        )
        .getSingleOrNull();
    if (row == null) return (state: null, remoteSourceId: null);
    return (
      state: row.readNullable<String>('conflict_state'),
      remoteSourceId: row.readNullable<String>('conflict_remote_source_id'),
    );
  }

  static const _publicationDestination = '''
    (SELECT family_id FROM typed_family_mirror_destination WHERE singleton=1) IS ?
  ''';
  static const _activeScope =
      '''
    SELECT 1 FROM family_sync_identity
    WHERE singleton=1 AND enabled=1 AND owner_uid=? AND source_id=?
      AND enabled_revision=? AND $_publicationDestination
      AND device_lease IS ? AND conflict_state IS NULL
  ''';
  static const _preparedScope =
      '''
    SELECT 1 FROM typed_family_mirror_generation AS generation
    JOIN family_sync_identity AS identity USING(singleton, owner_uid, source_id)
    WHERE identity.singleton=1 AND identity.enabled=1
      AND identity.owner_uid=? AND identity.source_id=? AND identity.enabled_revision=?
      AND generation.consent_revision=identity.enabled_revision
      AND $_publicationDestination
      AND identity.device_lease IS ? AND identity.conflict_state IS NULL
  ''';
  static const _executorMatches = '''
    (? IS NULL OR EXISTS (
      SELECT 1 FROM typed_family_mirror_executor WHERE singleton=1 AND assignment=?
    ))
  ''';

  /// Opens a consistent snapshot of tokens and current exported row contents.
  Future<List<TypedFamilyMirrorChange>> pending(
    TypedFamilyMirrorScope scope, {
    int limit = 25,
  }) => db.transaction(() async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    final executor = scope.executorAssignment;
    if (executor != null && !await isExecutor(executor)) return [];
    if (!await _prepare(scope)) return [];
    final rows = await db
        .customSelect(
          '''
      SELECT changes.kind, changes.entity_id, changes.token, changes.is_deleted,
        keys.mirror_id
      FROM typed_family_mirror_changes AS changes
      LEFT JOIN typed_family_mirror_document_key AS keys
        ON keys.owner_uid=? AND keys.source_id=? AND keys.kind=changes.kind
        AND keys.entity_id=changes.entity_id
      WHERE changes.is_synced=0 AND changes.rejected_token IS NOT changes.token
        AND changes.kind IN ($_kindPlaceholders)
      ORDER BY changes.queue_seq, changes.rowid LIMIT ?
    ''',
          variables: [
            Variable(scope.ownerUid),
            Variable(scope.sourceId),
            for (final kind in _integrations.keys) Variable(kind),
            Variable(limit),
          ],
        )
        .get();
    final result = <TypedFamilyMirrorChange>[];
    for (final row in rows) {
      final kind = row.read<String>('kind');
      final id = row.read<String>('entity_id');
      final integration = _integrations[kind]!;
      final deleted = row.read<int>('is_deleted') == 1;
      final payload = deleted ? null : await _readPayload(integration, id);
      result.add(
        TypedFamilyMirrorChange(
          kind: kind,
          id: id,
          token: row.read<String>('token'),
          payload: payload,
          mirrorId: row.readNullable<String>('mirror_id'),
        ),
      );
    }
    return result;
  });

  /// Suppresses only the rejected version. An edited row remains eligible.
  Future<void> reject(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change,
  ) async {
    await db.customUpdate(
      '''
      UPDATE typed_family_mirror_changes SET rejected_token=token
      WHERE kind=? AND entity_id=? AND token=? AND is_synced=0
        AND EXISTS ($_preparedScope) AND $_executorMatches
      ''',
      variables: [
        Variable(change.kind),
        Variable(change.id),
        Variable(change.token),
        ...scope._publicationVariables,
        Variable(scope.executorAssignment),
        Variable(scope.executorAssignment),
      ],
    );
  }

  /// Acknowledge one committed batch in a single local transaction. The
  /// existing exact-token checks still apply to every row independently.
  Future<void> acknowledgeBatch(
    TypedFamilyMirrorScope scope,
    List<TypedFamilyMirrorChange> changes,
  ) => db.transaction(() async {
    for (final change in changes) {
      await _acknowledge(scope, change);
    }
  });

  /// Confirms only the exact token for the currently enabled consent generation.
  Future<bool> acknowledge(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change,
  ) => db.transaction(() => _acknowledge(scope, change));

  Future<bool> _acknowledge(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change,
  ) async {
    final integration = _integrations[change.kind];
    if (integration == null) return false;
    final acknowledged = await db.customUpdate(
      '''
      UPDATE typed_family_mirror_changes SET is_synced=1
      WHERE kind=? AND entity_id=? AND token=? AND is_synced=0 AND is_deleted=?
        AND rejected_token IS NOT token
        AND EXISTS ($_preparedScope) AND $_executorMatches
      ''',
      variables: [
        Variable(change.kind),
        Variable(change.id),
        Variable(change.token),
        Variable(change.deleted ? 1 : 0),
        ...scope._publicationVariables,
        Variable(scope.executorAssignment),
        Variable(scope.executorAssignment),
      ],
    );
    if (acknowledged == 0) return false;
    if (!change.deleted) {
      final updated = await db.customUpdate(
        '''
        UPDATE "${integration.table}" SET is_synced=1
        WHERE ${familyMirrorKeySql(integration)}=?
        ''',
        variables: [Variable(change.id)],
      );
      if (updated != 1) {
        throw StateError('Current family mirror row disappeared before ACK');
      }
    }
    return true;
  }

  Future<bool> isMealConfirmed(TypedFamilyMirrorScope scope, int mealId) async {
    return await confirmedMealVersion(scope, mealId) != null;
  }

  Future<({String mirrorId, String token})?> confirmedMealVersion(
    TypedFamilyMirrorScope scope,
    int mealId,
  ) => confirmedRecordVersion(scope, kind: 'meals', id: '$mealId');

  Future<({String mirrorId, String token})?> confirmedRecordVersion(
    TypedFamilyMirrorScope scope, {
    required String kind,
    required String id,
  }) async {
    final row = await db
        .customSelect(
          '''
      SELECT changes.token, COALESCE(keys.mirror_id, changes.entity_id) AS mirror_id
      FROM typed_family_mirror_changes AS changes
      LEFT JOIN typed_family_mirror_document_key AS keys
        ON keys.owner_uid=? AND keys.source_id=? AND keys.kind=changes.kind
        AND keys.entity_id=changes.entity_id
      WHERE changes.kind=? AND changes.entity_id=?
        AND changes.is_synced=1 AND changes.is_deleted=0
        AND EXISTS ($_preparedScope)
      ''',
          variables: [
            Variable(scope.ownerUid),
            Variable(scope.sourceId),
            Variable(kind),
            Variable(id),
            ...scope._publicationVariables,
          ],
        )
        .getSingleOrNull();
    return row == null
        ? null
        : (
            mirrorId: row.read<String>('mirror_id'),
            token: row.read<String>('token'),
          );
  }

  Future<bool> _prepare(TypedFamilyMirrorScope scope) async {
    final prepared = await db
        .customSelect(_preparedScope, variables: scope._publicationVariables)
        .getSingleOrNull();
    if (prepared != null) return true;
    final active = await db
        .customSelect(_activeScope, variables: scope._publicationVariables)
        .getSingleOrNull();
    if (active == null) return false;

    // First export never adopts flag values or ACK from an older protocol or
    // an older consent generation. Retained deletion keys reconcile absences.
    await db.customStatement('''
      UPDATE typed_family_mirror_changes
      SET token=lower(hex(randomblob(16))), is_synced=0
      WHERE is_deleted=1
    ''');
    for (final integration in familyMirrorIntegrations) {
      await db.customStatement(
        upsertTypedFamilyMirrorChanges(
          integration,
          familyMirrorKeySql(integration),
          from: 'FROM "${integration.table}"',
          where: familyMirrorEligibleSql(integration),
        ),
      );
      await db.customStatement('''
        UPDATE "${integration.table}" SET is_synced=0, is_deleted=0
        WHERE is_synced<>0 OR is_deleted<>0
      ''');
    }
    await db.customStatement(
      '''
      INSERT INTO typed_family_mirror_generation
        (singleton, owner_uid, source_id, consent_revision)
      VALUES (1, ?, ?, ?)
      ON CONFLICT(singleton) DO UPDATE SET owner_uid=excluded.owner_uid,
        source_id=excluded.source_id, consent_revision=excluded.consent_revision
      ''',
      [scope.ownerUid, scope.sourceId, scope.consentRevision],
    );
    return true;
  }

  Future<Map<String, dynamic>> _readPayload(
    FamilyMirrorIntegration integration,
    String id,
  ) async {
    final row = await db
        .customSelect(
          '''
      SELECT ${familyMirrorPayloadSql(integration)} AS payload
      FROM "${integration.table}"
      WHERE ${familyMirrorKeySql(integration)}=?
      ''',
          variables: [Variable(id)],
        )
        .getSingle();
    return jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
  }
}
