import 'package:drift/drift.dart';

/// Owns the Drift account and source independently of the mirror transport.
class FamilyMirrorIdentityStore {
  const FamilyMirrorIdentityStore(this.db);

  final GeneratedDatabase db;

  Future<bool> enabledAt(int revision) async {
    final settings = await db
        .customSelect(
          'SELECT enabled,enabled_revision FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    return settings.read<int>('enabled') == 1 &&
        settings.read<int>('enabled_revision') == revision;
  }

  Future<String> sourceForOwner(String uid) async =>
      (await _identityFor(uid)).read<String>('source_id');

  Future<String> bindOwner(String uid) => db.transaction(() async {
    final row = await _identityFor(uid);
    if (row.readNullable<String>('owner_uid') == null) {
      await db.customStatement(
        'UPDATE family_sync_identity SET owner_uid=? WHERE singleton=1',
        [uid],
      );
    }
    return row.read<String>('source_id');
  });

  Future<QueryRow> _identityFor(String uid) async {
    final row = await db
        .customSelect(
          'SELECT owner_uid,source_id FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    final owner = row.readNullable<String>('owner_uid');
    if (owner != null && owner != uid) {
      throw StateError(
        'The local database belongs to a different family account',
      );
    }
    return row;
  }
}
