import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/drift/database_impl.dart' show DatabaseImpl;
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../planning/family_ingredient_draft_values.dart';

/// Applies a caregiver's new ingredient with the same insert and validation
/// used by the local creator. The receipt survives a failed Firestore reply.
class TypedCaregiverIngredientReceiver {
  const TypedCaregiverIngredientReceiver(this.db);

  final DatabaseImpl db;

  Future<int> receive(
    TypedFamilyMirrorScope scope, {
    required String operationId,
    required Map<String, Object?> payload,
  }) => receiveRecord(
    scope,
    operationId: operationId,
    payload: payload,
    kind: 'ingredients',
    save: () async => (await db.createIngredient(
      familyIngredientDraftFromValues(payload),
    )).id,
  );

  Future<int> receiveRecord(
    TypedFamilyMirrorScope scope, {
    required String operationId,
    required Map<String, Object?> payload,
    required String kind,
    required Future<int> Function() save,
    bool bindDocumentKey = true,
  }) => db.transaction(() async {
    final identity = [scope.ownerUid, scope.sourceId, scope.consentRevision];
    final active = await db
        .customSelect(
          'SELECT 1 FROM family_sync_identity WHERE singleton=1 AND enabled=1 '
          'AND owner_uid=? AND source_id=? AND enabled_revision=?',
          variables: [for (final value in identity) Variable(value)],
        )
        .getSingleOrNull();
    if (active == null) throw StateError('Caregiver ingredient scope changed');
    final executor = scope.executorAssignment;
    if (executor != null &&
        !await TypedFamilyMirrorStore(db).isExecutor(executor)) {
      throw StateError('Caregiver operation executor changed');
    }

    final key = [
      ...identity,
      kind == 'ingredients' ? operationId : '$kind/$operationId',
    ];
    final request = jsonEncode({
      for (final field in payload.keys.toList()..sort()) field: payload[field],
    });
    final previous = await db
        .customSelect(
          'SELECT request, local_id FROM typed_caregiver_ingredient_receipt '
          'WHERE owner_uid=? AND source_id=? AND consent_revision=? AND operation_id=?',
          variables: [for (final value in key) Variable(value)],
        )
        .getSingleOrNull();
    if (previous != null) {
      if (previous.read<String>('request') != request) {
        throw const FormatException('Caregiver payload changed after receipt');
      }
      return previous.read<int>('local_id');
    }

    final id = await save();
    if (bindDocumentKey && operationId.startsWith('draft_')) {
      await db.customStatement(
        'INSERT INTO typed_family_mirror_document_key '
        '(owner_uid, source_id, kind, entity_id, mirror_id) VALUES (?, ?, ?, ?, ?)',
        [scope.ownerUid, scope.sourceId, kind, '$id', operationId],
      );
    }
    await db.customStatement(
      'INSERT INTO typed_caregiver_ingredient_receipt '
      '(owner_uid, source_id, consent_revision, operation_id, request, local_id) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [...key, request, id],
    );
    return id;
  });
}
