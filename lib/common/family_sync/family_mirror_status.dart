import 'package:drift/drift.dart';

import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../core/firebase/family_mirror_firebase_config.dart';
import 'family_mirror_integration.dart';

enum FamilyMirrorStatus {
  hidden,
  syncing,
  waiting,
  failed,
  blocked,
  synchronized,
  foreignSource,
  superseded,
}

Future<FamilyMirrorStatus> readFamilyMirrorStatus(DatabaseImpl db) async {
  if (typedFamilyMirrorRequested || await usesTypedFamilyMirror(db)) {
    final kinds = [
      for (final integration in familyMirrorIntegrations) integration.kind,
    ];
    final placeholders = List.filled(kinds.length, '?').join(', ');
    final row = await db
        .customSelect(
          '''
      WITH pending_changes AS (
        SELECT rejected_token, token FROM typed_family_mirror_changes
        WHERE is_synced=0 AND kind IN ($placeholders)
      )
      SELECT identity.enabled,
        identity.conflict_state,
        EXISTS(
          SELECT 1 FROM typed_family_mirror_generation AS generation
          WHERE generation.singleton=1 AND generation.owner_uid=identity.owner_uid
            AND generation.source_id=identity.source_id
            AND generation.consent_revision=identity.enabled_revision
        ) AS prepared,
        EXISTS(SELECT 1 FROM pending_changes) AS pending,
        EXISTS(
          SELECT 1 FROM pending_changes WHERE rejected_token=token
        ) AS blocked
      FROM family_sync_identity AS identity WHERE identity.singleton=1
      ''',
          variables: [for (final kind in kinds) Variable(kind)],
        )
        .getSingle();
    if (row.read<int>('enabled') != 1) return FamilyMirrorStatus.hidden;
    final conflictState = row.readNullable<String>('conflict_state');
    if (conflictState == 'superseded') return FamilyMirrorStatus.superseded;
    if (conflictState == 'foreign_source') {
      return FamilyMirrorStatus.foreignSource;
    }
    if (row.read<int>('prepared') == 0) return FamilyMirrorStatus.waiting;
    if (row.read<int>('blocked') != 0) return FamilyMirrorStatus.blocked;
    if (row.read<int>('pending') != 0) return FamilyMirrorStatus.syncing;
    return FamilyMirrorStatus.synchronized;
  }
  final identity = await db
      .customSelect(
        'SELECT enabled, conflict_state FROM family_sync_identity WHERE singleton=1',
      )
      .getSingle();
  if (identity.read<int>('enabled') != 1) return FamilyMirrorStatus.hidden;
  final conflictState = identity.readNullable<String>('conflict_state');
  if (conflictState == 'superseded') return FamilyMirrorStatus.superseded;
  if (conflictState == 'foreign_source') {
    return FamilyMirrorStatus.foreignSource;
  }
  return FamilyMirrorStatus.waiting;
}
