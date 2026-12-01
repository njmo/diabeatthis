import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/features/dashboard/presentation/controllers/dashboard_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('both roles group the same meals and expose their own capabilities', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final child = container.read(
      dashboardControllerProvider(ApplicationDeviceMode.patient),
    );
    final caregiver = container.read(
      dashboardControllerProvider(ApplicationDeviceMode.caregiver),
    );
    expect(child.canControlMeal, isTrue);
    expect(caregiver.canControlMeal, isFalse);
    expect(caregiver.permissions.canCreateMeal, isTrue);

    final meals = [
      const Meal(id: 1, name: 'Active', status: 'eating'),
      const Meal(id: 2, name: 'Summary', status: 'eaten'),
      const Meal(id: 3, name: 'Untimed', status: 'planned'),
      Meal(
        id: 4,
        name: 'Later',
        status: 'planned',
        plannedAt: DateTime(2026, 11, 26, 17),
      ),
      Meal(
        id: 5,
        name: 'Earlier',
        status: 'planned',
        plannedAt: DateTime(2026, 11, 26, 12),
      ),
      const Meal(id: 6, name: 'History', status: 'summarized'),
    ];

    for (final controller in [child, caregiver]) {
      final view = controller.meals(meals);
      expect(view.active.map((meal) => meal.id), [1]);
      expect(view.toSummarize.map((meal) => meal.id), [2]);
      expect(view.planned.map((group) => group.meals.map((meal) => meal.id)), [
        [5, 4],
        [3],
      ]);
      expect(view.blockingMeal?.id, 1);
    }

    final reloading = child.meals(const [], blockingMeal: meals.first);
    expect(reloading.active, [meals.first]);
  });
}
