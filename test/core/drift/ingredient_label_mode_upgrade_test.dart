import 'dart:io';

import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/basal_schema_columns.dart';

void main() {
  test(
    'version 12 keeps ingredients while adding the label mode and barcode',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ingredient-v12-',
      );
      final file = File('${directory.path}/database.sqlite');
      var db = DatabaseImpl(NativeDatabase(file));
      try {
        await db.customSelect('SELECT 1 FROM ingredient').get();
        // Before version 13 the ingredient table had no label mode and
        // before version 14 no barcode.
        await db.customStatement('PRAGMA foreign_keys = OFF');
        await db.customStatement('DROP TABLE ingredient');
        await db.customStatement('''
        CREATE TABLE ingredient (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          carbs_per_100g REAL NOT NULL,
          fat_per_100g REAL NOT NULL,
          fiber_per_100g REAL NOT NULL,
          protein_per_100g REAL NOT NULL,
          ig INTEGER,
          nutrition_confidence REAL NOT NULL,
          brand TEXT,
          is_reference INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL DEFAULT 1000,
          updated_at INTEGER NOT NULL DEFAULT 1000,
          is_synced BOOL NOT NULL DEFAULT 0,
          UNIQUE (name, brand)
        )
      ''');
        await db.customStatement(
          "INSERT INTO ingredient (id, name, carbs_per_100g, fat_per_100g, fiber_per_100g, protein_per_100g, nutrition_confidence, brand, created_at) VALUES (7, 'Rice', 78, 1, 2, 7, 0.9, 'Mill', 1234)",
        );
        await db.customStatement(
          'ALTER TABLE device_status DROP COLUMN aaps_predictions_json',
        );
        await db.customStatement(
          'ALTER TABLE device_status DROP COLUMN insulin_activity_at',
        );
        for (final column in basalSchemaColumns) {
          await db.customStatement(
            'ALTER TABLE device_status DROP COLUMN $column',
          );
        }
        await db.customStatement('PRAGMA user_version = 12');
        await db.close();

        db = DatabaseImpl(NativeDatabase(file));
        final rice = (await db.select(db.ingredient).get()).single;
        expect(rice.id, 7);
        expect(rice.name, 'Rice');
        expect(rice.brand, 'Mill');
        expect(rice.carbsPer100g, 78);
        expect(rice.nutritionConfidence, 0.9);
        expect(rice.createdAt, 1234);
        expect(rice.carbsLabelMode, 'non_eu');
        expect(rice.barcode, isNull);
        final indexes = await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'ingredient_barcode_unique'",
            )
            .get();
        expect(indexes, hasLength(1));
      } finally {
        await db.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
