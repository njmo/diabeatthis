import 'dart:io';

import 'package:diabeatthis/common/family_sync/mirrored_database.dart';
import 'package:diabeatthis/common/meal/drift_meal_write_port.dart';
import 'package:diabeatthis/common/meal/meal_write_port.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/ingredients/data/drafts/ingredient_draft.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

class _Publication implements MirrorPublication {
  @override
  void cancelPendingRun() {}
  _Publication(this.wake);

  final void Function() wake;
  int wakes = 0;

  @override
  void requestSync() {
    wakes++;
    wake();
  }
}

void main() {
  test('child dashboard reads timed and untimed plans from Drift', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final today = DateTime(2026, 11, 26, 12);
    final container = ProviderContainer(
      overrides: [
        appDatabaseScopeProvider.overrideWithValue(patientDatabaseScope),
        databaseProvider.overrideWithValue(db),
        databaseMirrorPublicationProvider.overrideWithValue(
          _Publication(() {}),
        ),
        timeNowProvider.overrideWith((ref) => Stream.value(today)),
      ],
    );
    addTearDown(container.dispose);
    final writer = container.read(mealWritePortProvider);
    await writer.create(MealCreation(name: 'Timed', plannedAt: today));
    await writer.create(
      const MealCreation(name: 'Untimed', plannedDay: '2026-11-26'),
    );
    final dashboard = container.listen(
      dashboardMealsProvider.future,
      (_, _) {},
    );
    addTearDown(dashboard.close);
    final meals = await dashboard.read();
    expect(
      meals.map((meal) => meal.name),
      unorderedEquals(['Timed', 'Untimed']),
    );
  });

  test(
    'ingredient saves in application database and wakes after commit',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final publication = _Publication(() {});
      final container = ProviderContainer(
        overrides: [
          appDatabaseScopeProvider.overrideWithValue(patientDatabaseScope),
          databaseProvider.overrideWithValue(db),
          databaseMirrorPublicationProvider.overrideWithValue(publication),
        ],
      );
      addTearDown(container.dispose);
      final database = container.read(primaryDatabaseProvider);
      final ingredient = await database.createIngredient(
        const IngredientDraft.draft(
          name: 'Mirror apple',
          carbsPer100g: 10,
          fatPer100g: 1,
          fiberPer100g: 2,
          proteinPer100g: 1,
          nutritionConfidence: 1,
          isReference: false,
        ),
      );
      expect(ingredient.id, greaterThan(0));
      expect(publication.wakes, 1);
      final results = await database.searchIngredients('Mirror apple');
      expect(results.single.localIngredientId, ingredient.id);
    },
  );

  test(
    'wake sees the whole committed transaction from a second connection',
    () async {
      final dir = await Directory.systemTemp.createTemp('mirrored-database');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/db.sqlite');
      final db = DatabaseImpl(NativeDatabase(file));
      addTearDown(db.close);
      final observer = sqlite3.open(file.path);
      addTearDown(observer.dispose);
      final observed = <String>[];
      final publication = _Publication(() {
        observed.add(
          observer.select('SELECT name FROM meal').single['name'] as String,
        );
      });
      final mirror = MirroredDatabase(
        local: db,
        localMeals: DriftMealWritePort(db),
        remote: publication,
      );

      final id = await mirror.transaction(() async {
        final meal = await mirror.create(const MealCreation(name: 'First'));
        await mirror.transaction(
          () => mirror.update(meal.id, const MealUpdate(name: 'Final')),
        );
        expect(publication.wakes, 0);
        return meal.id;
      });

      expect(observed, ['Final']);
      expect((await mirror.findMeal(id))?.name, 'Final');
      expect((await mirror.watchMeals().first).single.id, id);
    },
  );

  test(
    'a rolled-back savepoint or an unchanged write does not wake publication',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final publication = _Publication(() {});
      final mirror = MirroredDatabase(
        local: db,
        localMeals: DriftMealWritePort(db),
        remote: publication,
      );

      await mirror.transaction(() async {
        await expectLater(
          mirror.transaction(() async {
            await mirror.create(const MealCreation(name: 'Discarded'));
            throw StateError('Rollback');
          }),
          throwsStateError,
        );
        expect(await mirror.update(404, const MealUpdate(name: 'Missing')), 0);
      });

      expect(publication.wakes, 0);
      expect(await mirror.watchMeals().first, isEmpty);
    },
  );

  test(
    'configured providers share the decorator and wake errors preserve the meal',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final publication = _Publication(
        () => throw StateError('Wake unavailable'),
      );
      final local = ProviderContainer(
        overrides: [
          appDatabaseScopeProvider.overrideWithValue(patientDatabaseScope),
          databaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(local.dispose);
      expect(local.read(primaryDatabaseProvider), same(db));
      expect(local.read(mealWritePortProvider), isA<DriftMealWritePort>());

      final mirrored = ProviderContainer(
        overrides: [
          appDatabaseScopeProvider.overrideWithValue(patientDatabaseScope),
          databaseProvider.overrideWithValue(db),
          databaseMirrorPublicationProvider.overrideWithValue(publication),
        ],
      );
      addTearDown(mirrored.dispose);
      final writer = mirrored.read(mealWritePortProvider);
      expect(mirrored.read(primaryDatabaseProvider), same(writer));
      expect(mirrored.read(mealWriterProvider), same(writer));
      final meal = await writer.create(const MealCreation(name: 'Committed'));
      expect((await db.findMeal(meal.id))?.name, 'Committed');
      expect(publication.wakes, 1);
    },
  );
}
