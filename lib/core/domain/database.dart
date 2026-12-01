import '../../common/ingredient_catalog/ingredient_search_item.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import 'model/ingredient.dart';
import 'model/meal.dart';

abstract interface class Database {
  Future<void> cancelMirroringQueue();
  Future<List<IngredientSearchItem>> searchIngredients(
    String query, {
    int limit = 20,
  });
  Future<Ingredient> createIngredient(IngredientDraft draft);
  Stream<List<Meal>> watchMeals();
  Stream<List<Meal>> watchMealsForToday();
  Stream<List<Meal>> watchPlannedMealsForDay(DateTime day);
  Stream<List<Meal>> watchMealHistory();
  Future<Meal?> findMeal(int id);
  Future<Meal?> findMealForMonitoring(DateTime now);
}

abstract interface class IngredientCreationAvailability {
  bool get canCreateIngredient;
}

abstract interface class FamilyMealCreator {
  Future<int> createFamilyMeal(Map<String, Object?> values);
}

abstract interface class MealWriter {
  Future<void> setMealStatus(int id, String status);
  Future<void> deleteMeal(int id);
}
