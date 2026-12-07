import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/platform/aaps_launcher.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/mappers/meal_drift_mapper.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/meal_advisor_result_provider.dart';
import 'package:diabeatthis/features/dashboard/data/utils/meal_advisor.dart';
import 'package:diabeatthis/features/meal_advisor/data/providers/extended_carbs_schedule_settings_provider.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/wbt_extended_carbs_calculator.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/complete_meal_use_case.dart';
import 'package:diabeatthis/features/meal_summary/presentation/utils/meal_summary_carbs_delta.dart';
import 'package:diabeatthis/features/meal_summary/presentation/utils/open_meal_completion_result.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../foreground/utils/fake_notifications_controller.dart';

void main() {
  testWidgets(
    "completing a meal opens AAPS with the monitor's request, not the "
    "meal advice's schedule",
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final requestedAt = DateTime(2026, 12, 7, 12, 30);
      final mealId = await db
          .into(db.meal)
          .insert(
            MealCompanion.insert(
              name: 'Lunch',
              plannedAt: Value(1),
              status: const Value('waiting-for-bolus'),
              addOnBolusContext: Value(
                MealAddOnBolusContext(
                  originalStatus: 'bolused-eating',
                  eatingStartedAt: DateTime(2026, 12, 7, 12),
                  requestedAt: requestedAt,
                  coveredCarbs: 40,
                  statusCoveredCarbs: 40,
                  reportedExtendedCarbs: 11,
                  requestedCarbs: 0,
                  requestedExtendedCarbs: 11,
                  awaitingBolus: false,
                  bolusConfirmed: true,
                ).encode(),
              ),
            ),
          );
      final meal = (await db.mealDao.getMealById(mealId))!.toDomain();
      final notifications = FakeNotificationsController();
      Future<void>? operation;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            getMealAdviceProvider.overrideWith(
              (ref, _) async => MealAdvice.full(
                MealDecision.eatNowBolusLater,
                null,
                DateTime(2026, 12, 7),
                extendedCarbs: const WbtExtendedCarbsSuggestion(
                  kcal: 110,
                  wbt: 1.1,
                  grams: 11,
                  scheduleSettings: ExtendedCarbsScheduleSettings(
                    deliveryMode: ExtendedCarbsDeliveryMode.extraBolus,
                    delayMinutes: 0,
                    durationMinutes: 60,
                  ),
                ),
              ),
            ),
            extendedCarbsScheduleSettingsProvider.overrideWith(
              (_) async => const ExtendedCarbsScheduleSettings(
                delayMinutes: 30,
                durationMinutes: 180,
              ),
            ),
            notificationsControllerUiProvider.overrideWithValue(notifications),
            aapsLauncherProvider.overrideWithValue(_Launcher()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => operation = openMealCompletionResult(
                    context: context,
                    ref: ref,
                    result: MealCompletionResult(
                      meal: meal,
                      requiresBolus: true,
                      consumedCarbs: 40,
                      consumedExtendedCarbs: 11,
                      endedAt: requestedAt,
                      aapsCarbs: const MealSummaryAapsCarbs(
                        carbs: 0,
                        extendedCarbs: 11,
                      ),
                    ),
                  ),
                  child: const Text('Complete'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Complete'));
      await tester.pumpAndSettle();
      await operation;

      final event =
          notifications.shownEvents.single
              as AapsBolusSuggestionNotificationEvent;
      expect(event.carbs, 0);
      expect(event.extendedCarbs, 11);
      expect(event.openMealRequestAt, requestedAt);
      expect(
        event.extendedCarbsDeliveryMode,
        ExtendedCarbsDeliveryMode.extendedCarbs,
      );
      expect(event.extendedCarbsDelayMinutes, 30);
      expect(event.extendedCarbsDurationMinutes, 180);
    },
  );
}

class _Launcher extends AapsLauncher {
  @override
  Future<AapsLaunchResult> openAaps() async => AapsLaunchResult.opened;
}
