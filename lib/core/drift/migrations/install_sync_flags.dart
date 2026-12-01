import 'package:drift/drift.dart';

/// Installs physical flags on both Drift tables and tables created by SQL.
Future<void> installSyncFlags(GeneratedDatabase db) async {
  await db.transaction(() async {
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_schema WHERE type = 'table' "
          "AND name NOT GLOB 'sqlite_*'",
        )
        .get();
    for (final row in tables) {
      final name = row.read<String>('name').replaceAll('"', '""');
      final columns = await db.customSelect('PRAGMA table_info("$name")').get();
      final existing = columns
          .map((column) => column.read<String>('name'))
          .toSet();
      for (final flag in ['is_synced', 'is_deleted']) {
        if (!existing.contains(flag)) {
          await db.customStatement(
            'ALTER TABLE "$name" ADD COLUMN $flag INTEGER NOT NULL DEFAULT 0',
          );
        }
      }
    }
  });
}
