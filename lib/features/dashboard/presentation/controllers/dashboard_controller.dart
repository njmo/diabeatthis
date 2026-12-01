import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/app_mode/application_permissions.dart';
import '../../../../core/domain/model/meal.dart';
import '../../../../core/domain/model/meal_status_flow.dart';
import '../../../meals/presentation/widgets/meal_progress/meal_schedule_group.dart';
import '../../data/providers/dashboard_meals_provider.dart';
import '../models/dashboard_meals_view_model.dart';

final dashboardControllerProvider = Provider.autoDispose
    .family<DashboardController, ApplicationDeviceMode>(
      (ref, role) =>
          DashboardController(ref.watch(permissionsForRoleProvider(role))),
    );

typedef DashboardMealsScope = ({
  ApplicationDeviceMode role,
  Meal? blockingMeal,
});

final dashboardMealsViewProvider = Provider.autoDispose
    .family<AsyncValue<DashboardMealsViewModel>, DashboardMealsScope>((
      ref,
      scope,
    ) {
      final controller = ref.watch(dashboardControllerProvider(scope.role));
      return ref
          .watch(dashboardMealsProvider)
          .whenData(
            (meals) =>
                controller.meals(meals, blockingMeal: scope.blockingMeal),
          );
    }, dependencies: [dashboardMealsProvider]);

class DashboardController {
  const DashboardController(this.permissions);

  final ApplicationPermissions permissions;

  bool get canControlMeal => permissions.canControlMeal;

  DashboardMealsViewModel meals(List<Meal> meals, {Meal? blockingMeal}) {
    final visible = [
      if (blockingMeal != null &&
          !meals.any((meal) => meal.id == blockingMeal.id))
        blockingMeal,
      ...meals,
    ].where((meal) => mealStatusAppearsOnDashboard(meal.status)).toList();
    final active = visible
        .where((meal) => mealStatusBlocksAnotherMealActivation(meal.status))
        .toList();
    return DashboardMealsViewModel(
      active: active,
      toSummarize: visible
          .where((meal) => mealStatusReadyToSummarize(meal.status))
          .toList(),
      planned: mealScheduleGroups(visible),
      blockingMeal: blockingMeal ?? active.firstOrNull,
    );
  }
}
