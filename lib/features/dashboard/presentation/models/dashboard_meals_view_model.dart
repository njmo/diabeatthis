import '../../../../core/domain/model/meal.dart';
import '../../../meals/presentation/widgets/meal_progress/meal_schedule_group.dart';

class DashboardMealsViewModel {
  const DashboardMealsViewModel({
    required this.active,
    required this.toSummarize,
    required this.planned,
    required this.blockingMeal,
  });

  final List<Meal> active;
  final List<Meal> toSummarize;
  final List<MealScheduleGroup> planned;
  final Meal? blockingMeal;
}
