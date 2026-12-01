import '../../../common/meal/meal_category.dart';
import '../../domain/model/meal.dart';

Meal decodeFamilyMirrorMeal(Map payload) => Meal(
  id: payload['id'] as int,
  name: payload['name'] as String,
  status: payload['status'] as String?,
  purpose: MealPurpose.fromStorage(payload['purpose'] as String?),
  category: MealCategory.fromStorage(payload['category'] as String?),
  plannedAt: _date(payload['planned_at']),
  plannedDay: payload['planned_day'] as String?,
  createdAt: _date(payload['created_at']),
  updatedAt: _date(payload['updated_at']),
  eatenAt: _date(payload['eaten_at']),
  carbs: (payload['carbs'] as num?)?.toInt(),
  insulin: (payload['insulin'] as num?)?.toDouble(),
  glucose: (payload['glucose'] as num?)?.toInt(),
  notes: payload['notes'] as String?,
  mealTemplateId: payload['meal_template_id'] as int?,
);

DateTime? _date(Object? milliseconds) => milliseconds is int
    ? DateTime.fromMillisecondsSinceEpoch(milliseconds)
    : null;
