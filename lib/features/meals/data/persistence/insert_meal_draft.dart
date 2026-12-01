import '../../../../common/meal/meal_write_port.dart';
import '../../../../core/domain/model/meal.dart' as domain;
import '../drafts/meal_draft.dart';

Future<domain.Meal> insertMealDraft(MealWritePort writer, MealDraft meal) =>
    writer.create(
      MealCreation(
        name: meal.name,
        category: meal.category,
        plannedAt: meal.plannedDay == null ? meal.plannedAt : null,
        plannedDay: meal.plannedDay,
        purpose: meal.purpose,
        status: meal.status,
        notes: meal.notes,
        mealTemplateId: meal.mealTemplateId,
        basedOnMealId: meal.basedOnMealId,
      ),
    );
