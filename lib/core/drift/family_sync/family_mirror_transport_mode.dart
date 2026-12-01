import 'package:drift/drift.dart';

import '../../../common/family_sync/family_mirror_integration.dart';
import '../../firebase/family_mirror_firebase_config.dart';

/// One persistent choice shared by the UI and foreground database connections.
Future<bool> usesTypedFamilyMirror(GeneratedDatabase db) async {
  final row = await db
      .customSelect(
        'SELECT typed FROM family_mirror_transport_mode WHERE singleton=1',
      )
      .getSingleOrNull();
  return row?.read<int>('typed') == 1;
}

/// A cutover build must not rely on legacy revisions while waiting for its grant.
Future<bool> requiresTypedFamilyMirror(GeneratedDatabase db) async =>
    typedFamilyMirrorRequested || await usesTypedFamilyMirror(db);

/// Legacy triggers are retired in the same transaction as the mode switch.
Future<void> retireLegacyMirrorCapture(GeneratedDatabase db) async {
  for (final integration in familyMirrorIntegrations) {
    for (final event in ['insert', 'update', 'delete']) {
      await db.customStatement(
        'DROP TRIGGER IF EXISTS "family_sync_${integration.table}_$event"',
      );
    }
  }
}
