import 'package:drift/native.dart';

import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/export_family_meal_restore.dart';
import '../../features/settings/data/database_backup_scope.dart';
import '../../features/settings/data/database_backup_service.dart';
import 'family_restore_manifest.dart';

/// Verifies and rehearses a meal slice in a disposable database.
Future<void> validateFamilyMealRestore({
  required FamilyRestoreManifest manifest,
  required RestoreRows rows,
  required String expectedSourceId,
  required String expectedGenerationId,
}) async {
  // Freeze the input before the first await so verification and the import
  // both operate on the same snapshot.
  final snapshot = {
    for (final table in rows.entries)
      table.key: [for (final row in table.value) Map<String, Object?>.of(row)],
  };
  final staging = DatabaseImpl(NativeDatabase.memory());
  try {
    manifest.verify(
      expectedSchemaVersion: staging.schemaVersion,
      expectedSourceId: expectedSourceId,
      expectedGenerationId: expectedGenerationId,
      expectedTables: familyMealRestoreColumns.keys.toSet(),
      rows: snapshot,
    );
    for (final table in familyMealRestoreColumns.entries) {
      final columns = table.value.toSet();
      for (final row in snapshot[table.key]!) {
        if (row.length != columns.length || !row.keys.every(columns.contains)) {
          throw const FormatException('Unexpected restore row fields');
        }
      }
    }

    // The importer preserves recorded facts and checks SQLite foreign keys.
    await DatabaseBackupService(staging).importFromJson({
      'formatVersion': DatabaseBackupService.formatVersion,
      'scope': DatabaseBackupScope.full.fileToken,
      'tables': snapshot,
    }, notifyAfterCommit: false);
  } finally {
    await staging.close();
  }
}
