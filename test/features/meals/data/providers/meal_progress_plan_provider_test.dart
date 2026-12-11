import 'dart:async';

import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' show DatabaseImpl;
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/meal_advisor_result_provider.dart';
import 'package:diabeatthis/features/dashboard/data/utils/meal_advisor.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_add_on_bolus_context_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_progress_plan_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'disposing progress before advice resolves does not use a stale ref',
    () async {
      const meal = Meal(id: 1, name: 'Lunch', status: 'eating');
      final db = DatabaseImpl(NativeDatabase.memory());
      final advice = Completer<MealAdvice?>();
      final adviceStarted = Completer<void>();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          mealAddOnBolusContextProvider(
            meal.id,
          ).overrideWithValue(const AsyncData(null)),
          getMealAdviceProvider(meal).overrideWith((ref) {
            adviceStarted.complete();
            return advice.future;
          }),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      container.read(databaseProvider);
      final progress = mealProgressPlanProvider(meal);
      final subscription = container.listen(progress, (_, _) {});
      await adviceStarted.future;
      // Keep the advice alive independently, as another UI consumer may do.
      final adviceSubscription = container.listen(
        getMealAdviceProvider(meal),
        (_, _) {},
      );
      subscription.close();
      await container.pump();
      expect(container.read(progress.exists), isFalse);

      advice.complete(null);
      await container.read(getMealAdviceProvider(meal).future);
      await container.pump();
      adviceSubscription.close();
    },
  );
}
