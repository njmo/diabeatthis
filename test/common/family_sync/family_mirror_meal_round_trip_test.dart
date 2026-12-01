import 'dart:convert';

import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/features/day_analysis/data/repositories/day_analysis_meal_repository.dart';
import 'package:diabeatthis/features/settings/data/database_backup_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('meal mirror preserves recorded facts and analysis on repeated restore', () async {
    final source = DatabaseImpl(NativeDatabase.memory());
    final restored = DatabaseImpl(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(restored.close);

    await source.transaction(() async {
      await source.customStatement(
        "INSERT INTO ingredient (id,name,carbs_per_100g,fiber_per_100g,fat_per_100g,protein_per_100g,nutrition_confidence) VALUES (1,'Bread',50,2,3,8,1)",
      );
      await source.ingredientDao.insertLocalOrigin(1);
      await source.customStatement(
        "INSERT INTO portion (id,name,unit_hint) VALUES (1,'Slice','piece')",
      );
      await source.customStatement(
        'INSERT INTO ingredient_portions (ingredient_id,portion_id,grams_per_portion) VALUES (1,1,30)',
      );
      await source.customStatement(
        "INSERT INTO meal (id,name,planned_at,status) VALUES (1,'Lunch',1000,'planned')",
      );
      await source.customStatement(
        'INSERT INTO meal_ingredients (id,meal_id,ingredient_id,portion_id,grams_per_portion_used,amount,quantity_confidence,created_at,updated_at) VALUES (1,1,1,1,30,2,1,1000,1000)',
      );
      await source.mealDao.updateMealStatus(1, 'eating');
      await source.mealDao.updateMealStatus(1, 'summarized');
    });
    await source.ingredientDao.writeIngredient(
      1,
      IngredientCompanion(carbsPer100g: Value(55)),
    );
    await source.customStatement(
      'UPDATE ingredient_portions SET grams_per_portion=40 WHERE ingredient_id=1 AND portion_id=1',
    );

    const mealTables = {
      'ingredient',
      'ingredient_status_history',
      'ingredient_origin',
      'portion',
      'ingredient_portions',
      'meal',
      'meal_ingredients',
      'meal_status_history',
    };
    final records = await FamilyMirrorOutbox(source).pending();
    final tables = {
      for (final integration in familyMirrorIntegrations)
        if (mealTables.contains(integration.table))
          integration.table: [
            for (final record in records)
              if (record.kind == integration.kind && !record.deleted)
                {
                  for (final column in integration.columns)
                    if (record.payload!.containsKey(column))
                      column: record.payload![column],
                },
          ],
    };
    expect(tables.keys, unorderedEquals(mealTables));
    expect(tables['ingredient_status_history']!.single['carbs_per_100g'], 50);
    expect(tables['meal_status_history'], hasLength(2));
    expect(tables['meal_ingredients']!.single['grams_per_portion_used'], 30);

    // Use the existing local restore path to verify the projected facts.
    final snapshot = jsonEncode({
      'formatVersion': DatabaseBackupService.formatVersion,
      'scope': 'full',
      'tables': tables,
    });
    final expected = await DayAnalysisMealRepository(source).loadMeal(1);
    final backup = DatabaseBackupService(restored);
    for (var attempt = 0; attempt < 2; attempt++) {
      await backup.importFromJson(jsonDecode(snapshot) as Map<String, Object?>);
      for (final table in mealTables) {
        final rows = await restored
            .customSelect('SELECT * FROM "$table"')
            .get();
        final columns = tables[table]!.first.keys;
        expect(
          rows.map(
            (row) => {for (final column in columns) column: row.data[column]},
          ),
          unorderedEquals(tables[table]!),
          reason: table,
        );
      }
      final actual = await DayAnalysisMealRepository(restored).loadMeal(1);
      expect(actual.name, expected.name);
      expect(actual.eatenAt, expected.eatenAt);
      expect(actual.ingredients, expected.ingredients);
      expect(actual.stages, expected.stages);
      expect(actual.window, expected.window);
    }
  });
}
