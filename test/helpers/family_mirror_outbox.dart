import 'dart:convert';

import 'package:drift/drift.dart';

import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/family_mirror_identity_store.dart';

import 'family_mirror_record.dart';

class FamilyMirrorOutbox {
  const FamilyMirrorOutbox(this.db);
  final DatabaseImpl db;
  Future<String> sourceForOwner(String uid) =>
      FamilyMirrorIdentityStore(db).sourceForOwner(uid);
  Future<String> bindOwner(String uid) =>
      FamilyMirrorIdentityStore(db).bindOwner(uid);

  Future<List<FamilyMirrorRecord>> pending({int limit = 25}) async {
    final rows = await db
        .customSelect(
          "SELECT *, (SELECT keys.mirror_id FROM typed_family_mirror_document_key AS keys JOIN family_sync_identity AS identity ON identity.singleton=1 AND keys.owner_uid=identity.owner_uid AND keys.source_id=identity.source_id WHERE keys.kind=family_sync_outbox.kind AND keys.entity_id=family_sync_outbox.entity_id AND keys.kind='ingredients') AS mirror_id FROM family_sync_outbox WHERE revision>acknowledged_revision ORDER BY kind, entity_id LIMIT ?",
          variables: [Variable(limit)],
        )
        .get();
    return rows
        .map(
          (row) => FamilyMirrorRecord(
            kind: row.read<String>('kind'),
            id: row.read<String>('entity_id'),
            revision: row.read<int>('revision'),
            deleted: row.read<int>('deleted') == 1,
            mirrorId: row.readNullable<String>('mirror_id'),
            payload: row.readNullable<String>('payload') == null
                ? null
                : jsonDecode(row.read<String>('payload'))
                      as Map<String, dynamic>,
          ),
        )
        .toList();
  }

  Future<void> acknowledge(
    String uid,
    String sourceId,
    List<FamilyMirrorRecord> records,
  ) => db.transaction(() async {
    final identity = await db
        .customSelect('SELECT * FROM family_sync_identity WHERE singleton=1')
        .getSingle();
    if (identity.readNullable<String>('owner_uid') != uid ||
        identity.read<String>('source_id') != sourceId) {
      throw StateError('Sync acknowledgement belongs to another source');
    }
    for (final record in records) {
      await db.customStatement(
        'UPDATE family_sync_outbox SET acknowledged_revision=? WHERE kind=? AND entity_id=? AND revision=?',
        [record.revision, record.kind, record.id, record.revision],
      );
    }
  });
}
