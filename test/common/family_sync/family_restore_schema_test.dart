import 'dart:convert';
import 'dart:io';

import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/export_family_meal_restore.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every Drift record and writable column has a restore scope', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final inventory =
        jsonDecode(File('docs/family-restore-schema.json').readAsStringSync())
            as Map<String, dynamic>;
    final sharedColumns = {
      for (final integration in familyMirrorIntegrations)
        integration.table: integration.columns.toSet(),
    };
    final tables = await db
        .customSelect(
          "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name",
        )
        .get();

    final tableNames = tables.map((row) => row.read<String>('name')).toSet();
    expect(tableNames.difference(inventory.keys.toSet()), isEmpty,
        reason: 'Tables missing from the restore inventory');
    expect(inventory.keys.toSet().difference(tableNames), isEmpty,
        reason: 'Inventory entries for retired tables');
    for (final integration in familyMirrorIntegrations) {
      final columns = await db
          .customSelect('PRAGMA table_xinfo("${integration.table}")')
          .get();
      final declaredTypes = {
        for (final column in columns)
          column.read<String>('name'): column.read<String>('type'),
      };
      for (final key in integration.keys) {
        expect(
          declaredTypes[key]?.toUpperCase(),
          'INTEGER',
          reason: '${integration.table}.$key is used in a mirror key',
        );
      }
    }
    for (final table in familyMealRestoreColumns.entries) {
      final scopes = inventory[table.key] as Map<String, dynamic>;
      expect(
        table.value,
        unorderedEquals(
          [
            ...?scopes['shared'] as List<dynamic>?,
            ...?scopes['restore'] as List<dynamic>?,
          ].where((field) => field != 'icon_asset_path'),
        ),
        reason: table.key,
      );
    }
    for (final entry in inventory.entries) {
      final table = entry.key;
      final scopes = (entry.value as Map<String, dynamic>)
          .cast<String, List<dynamic>>();
      final columns = await db
          .customSelect('PRAGMA table_xinfo("$table")')
          .get();
      final writableColumns = columns
          .where((row) => row.read<int>('hidden') == 0)
          .map((row) => row.read<String>('name'));
      expect(
        scopes.keys,
        everyElement(isIn(['shared', 'restore', 'local', 'review'])),
        reason: table,
      );
      expect(
        scopes.values.expand((fields) => fields),
        unorderedEquals(writableColumns),
        reason: table,
      );
      expect(
        scopes['shared'] ?? [],
        unorderedEquals(sharedColumns[table] ?? {}),
        reason: table,
      );
    }
  });
}
