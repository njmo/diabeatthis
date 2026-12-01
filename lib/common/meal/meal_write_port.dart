import '../../core/domain/model/meal.dart';
import 'meal_category.dart';

abstract interface class MealWritePort {
  Future<T> transaction<T>(Future<T> Function() action);
  Future<Meal> create(MealCreation draft);
  Future<int> update(int id, MealUpdate changes);
  Future<void> delete(int id);

  Future<bool> tryUpdateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  });
  Future<bool> interruptMeal(int id, {String? expectedStatus});
  Future<bool> summarizeConfirmedMealAfterBolus(int mealId);
}

abstract interface class MealHistoryWritePort {
  Future<void> updateMealStatus(int id, String status, {DateTime? occurredAt});

  Future<void> correctHistoryTime(MealHistoryEntry entry);
  Future<void> clearInterruptedEatingHistory(int mealId);
}

final class MealHistoryEntry {
  const MealHistoryEntry({
    required this.mealId,
    required this.status,
    required this.occurredAt,
  });

  final int mealId;
  final String status;
  final DateTime occurredAt;
}

final class MealCreation {
  const MealCreation({
    required this.name,
    this.category,
    this.plannedAt,
    this.plannedDay,
    this.purpose = MealPurpose.meal,
    this.status = 'planned',
    this.notes,
    this.mealTemplateId,
    this.basedOnMealId,
  });

  final String name;
  final MealCategory? category;
  final DateTime? plannedAt;
  final String? plannedDay;
  final MealPurpose purpose;
  final String status;
  final String? notes;
  final int? mealTemplateId;
  final int? basedOnMealId;
}

/// An explicit value for a nullable field. Omit the field to keep its value.
final class MealField<T> {
  const MealField(this.value);

  final T value;
}

final class MealUpdate {
  const MealUpdate({
    this.name,
    this.category,
    this.plannedAt,
    this.plannedDay,
    this.notes,
    this.createdAt,
  });

  final String? name;
  final MealField<MealCategory?>? category;
  final MealField<DateTime?>? plannedAt;
  final MealField<String?>? plannedDay;
  final MealField<String?>? notes;
  final DateTime? createdAt;
}
