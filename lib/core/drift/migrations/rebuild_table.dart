import 'package:drift/drift.dart';

/// Rebuilds [table] with [TableMigration] without copying columns that the
/// old table does not have yet.
///
/// An older migration step runs against the current table definition, which
/// may already contain columns added by later versions. Drift copies every
/// column that is not listed in `newColumns`, so a column that does not exist
/// yet would make the copy fail. Such columns start with their defaults
/// instead, and the later steps see them as already present.
Future<void> rebuildTable(
  GeneratedDatabase db,
  Migrator migrator,
  TableInfo<Table, dynamic> table, {
  List<GeneratedColumn> newColumns = const [],
  Map<GeneratedColumn, Expression> columnTransformer = const {},
}) async {
  final existing =
      (await db
              .customSelect('PRAGMA table_info("${table.actualTableName}")')
              .get())
          .map((row) => row.read<String>('name'))
          .toSet();
  final transformed = columnTransformer.keys.map((column) => column.name);
  final missing = table.$columns.where(
    (column) =>
        !existing.contains(column.name) &&
        !transformed.contains(column.name) &&
        !newColumns.any((listed) => listed.name == column.name),
  );
  await migrator.alterTable(
    // ignore: experimental_member_use
    TableMigration(
      table,
      newColumns: [...newColumns, ...missing],
      columnTransformer: columnTransformer,
    ),
  );
}
