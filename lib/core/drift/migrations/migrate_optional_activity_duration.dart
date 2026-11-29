import 'package:drift/drift.dart';

import '../database_impl.dart';
import 'rebuild_table.dart';

/// Preserve existing durations, identifiers and links while allowing sessions
/// whose end is recorded manually, for both one-off and recurring activities.
Future<void> migrateOptionalActivityDuration(
  DatabaseImpl db,
  Migrator migrator,
) async {
  await rebuildTable(db, migrator, db.activitySchedule);
  await rebuildTable(db, migrator, db.activityOccurrence);
}
