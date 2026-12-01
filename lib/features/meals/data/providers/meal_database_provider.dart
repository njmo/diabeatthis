import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/domain/model/ingredient.dart' as domain;
import '../../../../core/domain/model/meal.dart' as domain;
import '../../../../core/domain/model/portion.dart' as domain;
import '../../../../core/drift/database_impl.dart'
    show MealIngredientsCompanion;
import '../../../../core/drift/providers/database_provider.dart';
import '../../../dashboard/data/providers/time_now_provider.dart';
import '../drafts/meal_draft.dart';
import '../persistence/insert_meal_draft.dart';

part 'meal_database_provider.g.dart';

@Riverpod(keepAlive: true)
Future<void> updateMeal(Ref ref, domain.Meal meal, String status) async {
  await ref.read(mealWriterProvider).setMealStatus(meal.id, status);
}

@Riverpod(keepAlive: true)
Future<void> updateMealById(Ref ref, int mealId, String status) async {
  await ref.read(mealWriterProvider).setMealStatus(mealId, status);
}

@riverpod
Stream<List<domain.Meal>> mealsStream(Ref ref) {
  return ref.watch(patientAppDatabaseProvider).watchMeals();
}

@riverpod
Future<void> removeMealById(Ref ref, int mealId) async {
  await ref.watch(mealWriterProvider).deleteMeal(mealId);
}

@riverpod
Stream<List<domain.Meal>> mealsForTodayStream(Ref ref) {
  return ref.watch(patientAppDatabaseProvider).watchMealsForToday();
}

@riverpod
Stream<List<domain.Meal>> plannedMealsForTodayStream(Ref ref) {
  final db = ref.watch(patientAppDatabaseProvider);
  final today = ref.watch(
    timeNowProvider.select((time) {
      final now = (time.asData?.value ?? clock.now()).toLocal();
      return DateTime(now.year, now.month, now.day);
    }),
  );
  // Also includes unfinished active meals from previous days.
  return db.watchPlannedMealsForDay(today);
}

@riverpod
Stream<List<domain.Meal>> allMealsStream(Ref ref) {
  return ref.watch(patientAppDatabaseProvider).watchMealHistory();
}

@riverpod
Future<void> insertMealIngredient(
  Ref ref,
  domain.Ingredient ingredient,
  domain.Meal meal,
  domain.Portion? portion,
  double amount,
  double nutritionConfidence,
) async {
  final db = ref.watch(databaseProvider);
  await db.mealIngredientsDao.add(
    MealIngredientsCompanion.insert(
      mealId: meal.id,
      ingredientId: ingredient.id,
      portionId: Value(portion?.id),
      amount: Value(amount),
      quantityConfidence: nutritionConfidence,
    ),
  );
}

@riverpod
Future<void> insertExtraMealIngredient(
  Ref ref,
  domain.Ingredient ingredient,
  int mealId,
  domain.Portion? portion,
  double consumedAmount,
  double consumedQuantityConfidence,
) async {
  final db = ref.watch(databaseProvider);
  await db.mealIngredientsDao.add(
    MealIngredientsCompanion.insert(
      mealId: mealId,
      ingredientId: ingredient.id,
      portionId: Value(portion?.id),
      consumedAmount: Value(consumedAmount),
      consumedConfidence: Value(consumedQuantityConfidence),
      quantityConfidence: consumedQuantityConfidence,
      entryType: const Value('extra'),
    ),
  );
}

@riverpod
Future<domain.Meal?> getMealById(Ref ref, int id) async {
  return ref.read(patientAppDatabaseProvider).findMeal(id);
}

@riverpod
Future<domain.Meal?> getNearestMeal(Ref ref) async {
  return ref
      .read(patientAppDatabaseProvider)
      .findMealForMonitoring(clock.now());
}

@riverpod
Future<domain.Meal> insertMeal(Ref ref, MealDraft meal) async {
  return insertMealDraft(ref.watch(mealWritePortProvider), meal);
}
