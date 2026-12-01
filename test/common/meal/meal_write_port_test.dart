import 'package:diabeatthis/common/meal/drift_meal_write_port.dart';
import 'package:diabeatthis/common/meal/meal_category.dart';
import 'package:diabeatthis/common/meal/meal_write_port.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DatabaseImpl db;
  late MealWritePort meals;
  late MealHistoryWritePort history;
  final plannedAt = DateTime(2026, 11, 1, 12);

  setUp(() {
    db = DatabaseImpl(NativeDatabase.memory());
    final writes = DriftMealWritePort(db);
    meals = writes;
    history = writes;
  });

  tearDown(() => db.close());

  test('returns the saved meal ID and distinguishes cleared fields', () async {
    final meal = await meals.create(
      MealCreation(
        name: 'Lunch',
        category: MealCategory.lunch,
        plannedAt: plannedAt,
        notes: 'Pack ahead',
      ),
    );
    expect(meal.id, greaterThan(0));
    expect(meal.plannedAt, plannedAt);

    await meals.update(meal.id, const MealUpdate(notes: MealField(null)));
    final row = await db.mealDao.getMealById(meal.id);
    expect(row!.notes, isNull);
    expect(row.plannedAt, plannedAt.millisecondsSinceEpoch);
    expect(row.category, 'lunch');
  });

  test('rolls back both a status transition and its history', () async {
    final meal = await meals.create(
      MealCreation(name: 'Lunch', plannedAt: plannedAt),
    );

    await expectLater(
      meals.transaction(() async {
        expect(await meals.tryUpdateMealStatus(meal.id, 'eating'), isTrue);
        expect(
          (await db.select(db.mealStatusHistory).getSingle()).mealId,
          meal.id,
        );
        throw StateError('Abort the meal transaction');
      }),
      throwsStateError,
    );

    expect((await db.mealDao.getMealById(meal.id))!.status, 'planned');
    expect(await db.select(db.mealStatusHistory).get(), isEmpty);
  });

  test(
    'preserves history across replay, explicit correction and rejection',
    () async {
      final meal = await meals.create(
        MealCreation(name: 'Lunch', plannedAt: plannedAt),
      );
      await meals.tryUpdateMealStatus(meal.id, 'eating', occurredAt: plannedAt);
      final first = await db.select(db.mealStatusHistory).getSingle();
      await meals.tryUpdateMealStatus(meal.id, 'eating');
      expect(await db.select(db.mealStatusHistory).getSingle(), first);

      final correctedAt = plannedAt.add(const Duration(minutes: 2));
      await history.correctHistoryTime(
        MealHistoryEntry(
          mealId: meal.id,
          status: 'eating',
          occurredAt: correctedAt,
        ),
      );
      final corrected = await db.select(db.mealStatusHistory).getSingle();
      expect(corrected.id, first.id);
      expect(corrected.createdAt, correctedAt.millisecondsSinceEpoch);

      expect(
        await meals.interruptMeal(meal.id, expectedStatus: 'planned'),
        isFalse,
      );
      expect(
        await meals.interruptMeal(meal.id, expectedStatus: 'eating'),
        isTrue,
      );
      final interruptedHistory = await db.select(db.mealStatusHistory).get();
      expect(await meals.tryUpdateMealStatus(meal.id, 'eaten'), isFalse);
      expect(await db.select(db.mealStatusHistory).get(), interruptedHistory);

      await meals.delete(meal.id);
      expect(await db.mealDao.getMealById(meal.id), isNull);
      expect(await db.select(db.mealStatusHistory).get(), isEmpty);
    },
  );
}
