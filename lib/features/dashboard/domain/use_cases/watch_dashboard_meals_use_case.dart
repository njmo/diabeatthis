import '../../../../core/domain/database.dart';
import '../../../../core/domain/model/meal.dart';

class WatchDashboardMealsUseCase {
  const WatchDashboardMealsUseCase(this.database);

  final Database database;

  Stream<List<Meal>> call(DateTime day) =>
      database.watchPlannedMealsForDay(day);
}
