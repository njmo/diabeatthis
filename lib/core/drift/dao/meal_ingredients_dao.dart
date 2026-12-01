import 'package:drift/drift.dart';
import '../database_impl.dart';

part 'meal_ingredients_dao.g.dart';

@DriftAccessor(include: {'../schemas/tables/meal_ingredients.drift'})
class MealIngredientsDao extends DatabaseAccessor<DatabaseImpl>
    with _$MealIngredientsDaoMixin {
  MealIngredientsDao(super.db);

  Future<int> add(MealIngredientsCompanion entry) => transaction(() async {
    if (entry.gramsPerPortionUsed.present &&
        entry.gramsPerPortionUsed.value != null) {
      return into(db.mealIngredients).insert(entry);
    }
    final ingredientId = entry.ingredientId.value;
    final ingredient = await db.ingredientDao.getIngredientById(ingredientId);
    final portionId = entry.portionId.present ? entry.portionId.value : null;
    final double? grams;
    if (ingredient.isReference == 1) {
      grams = 100;
    } else if (portionId == null) {
      grams = 1;
    } else {
      grams = await db
          .amountIngredientPortion(ingredientId, portionId)
          .getSingleOrNull();
    }
    return into(
      db.mealIngredients,
    ).insert(entry.copyWith(gramsPerPortionUsed: Value(grams)));
  });

  Future<List<MealIngredient>> getMealIngredientsForMeal(int mealId) async {
    final ingredients = db.select(db.mealIngredients)
      ..where((tbl) => tbl.mealId.equals(mealId));
    return ingredients.get();
  }

  Future<int> confirmPortionConversion({
    required int entryId,
    required int mealId,
    required int ingredientId,
    required int portionId,
    required double grams,
  }) =>
      (update(db.mealIngredients)..where(
            (row) =>
                row.id.equals(entryId) &
                row.mealId.equals(mealId) &
                row.ingredientId.equals(ingredientId) &
                row.portionId.equals(portionId) &
                row.gramsPerPortionUsed.isNull(),
          ))
          .write(
            MealIngredientsCompanion(
              gramsPerPortionUsed: Value(grams),
              isSynced: const Value(false),
            ),
          );

  Future<void> updateMealIngredientConsumed(
    int mealIngredientId,
    double consumedAmount,
    double consumedConfidence,
  ) {
    return transaction(() async {
      final row = await (select(
        db.mealIngredients,
      )..where((row) => row.id.equals(mealIngredientId))).getSingleOrNull();
      if (row == null) return;
      final changed =
          row.consumedAmount != consumedAmount ||
          row.consumedConfidence != consumedConfidence ||
          row.isSynced;
      await (update(
        db.mealIngredients,
      )..where((row) => row.id.equals(mealIngredientId))).write(
        MealIngredientsCompanion(
          consumedAmount: Value(consumedAmount),
          consumedConfidence: Value(consumedConfidence),
          updatedAt: changed
              ? Value((DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000)
              : const Value.absent(),
          isSynced: const Value(false),
        ),
      );
    });
  }
}
