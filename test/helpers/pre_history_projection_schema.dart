import 'package:diabeatthis/core/drift/database_impl.dart';

/// Fixtures that mimic old databases using today's schema must remove capture
/// installed only by newer builds before downgrading columns or tables.
Future<void> removeHistoricalMirrorCapture(DatabaseImpl db) async {
  for (final table in [
    'meal_wizard_link',
    'meal_advisor_result',
    'stress_event',
  ]) {
    for (final event in ['insert', 'update', 'delete']) {
      await db.customStatement(
        'DROP TRIGGER IF EXISTS "typed_family_mirror_${table}_$event"',
      );
    }
  }
  // Meal status transitions now capture dependent meal advisor history.
  await db.customStatement(
    'DROP TRIGGER IF EXISTS typed_family_mirror_meal_update',
  );
  await db.customStatement(
    "DELETE FROM typed_family_mirror_export_migrations WHERE name IN ('history-projections-v1','history-projection-capture-v2')",
  );
}
