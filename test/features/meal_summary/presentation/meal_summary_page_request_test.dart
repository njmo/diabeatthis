import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/platform/aaps_launcher.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/features/meal_advisor/data/providers/extended_carbs_schedule_settings_provider.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/finalize_meal_summary_use_case.dart';
import 'package:diabeatthis/features/meal_summary/presentation/controllers/meal_summary_controller.dart';
import 'package:diabeatthis/features/meal_summary/presentation/models/meal_summary_draft.dart';
import 'package:diabeatthis/features/meal_summary/presentation/models/meal_summary_item_draft.dart';
import 'package:diabeatthis/features/meal_summary/presentation/screens/meal_summary_page.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../foreground/utils/fake_notifications_controller.dart';
import '../../../helpers/localized_material_app.dart';

final _requestedAt = DateTime(2026, 12, 7, 12, 30);

// The request the summary saves: the monitor follows it, waiting for eCarbs
// the plan already had, which the draft's own delta knows nothing about.
final _request = MealAddOnBolusContext(
  originalStatus: 'eaten',
  eatingStartedAt: DateTime(2026, 12, 7, 12),
  requestedAt: _requestedAt,
  coveredCarbs: 20,
  statusCoveredCarbs: 20,
  reportedExtendedCarbs: 12,
  requestedCarbs: 10,
  requestedExtendedCarbs: 12,
  awaitingBolus: true,
  bolusConfirmed: true,
);

void main() {
  testWidgets(
    "finishing a meal that needs a bolus opens AAPS for the saved request, "
    "not the draft's delta",
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.meal)
          .insert(
            MealCompanion.insert(
              id: const Value(1),
              name: 'Lunch',
              plannedAt: const Value(1),
              status: const Value('eaten'),
            ),
          );
      final notifications = FakeNotificationsController();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            mealSummaryControllerProvider.overrideWith2(
              (_) => _SummaryController(),
            ),
            finalizeMealSummaryUseCaseProvider.overrideWith(
              (ref) => _SavingRequestUseCase(ref, db),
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
          child: localizedMaterialApp(home: const MealSummaryPage(mealId: 1)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Zakończ posiłek'));
      await tester.pumpAndSettle();
      // The dialog does not tell the draft's own delta: AAPS gets the
      // request's amounts.
      expect(
        find.text(
          'Zapisano faktycznie zjedzoną ilość. Posiłek oczekuje na bolus.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      final event =
          notifications.shownEvents.single
              as AapsBolusSuggestionNotificationEvent;
      expect(event.openMealRequestAt, _requestedAt);
      expect(event.carbs, 10);
      expect(event.extendedCarbs, 12);
      expect(event.extendedCarbsDelayMinutes, 30);
      expect(event.extendedCarbsDurationMinutes, 180);
    },
  );
}

class _SummaryController extends MealSummaryControllerNotifier {
  @override
  Future<MealSummaryDraft> build(int mealId) async => MealSummaryDraft(
    mealId: 1,
    mealStatus: 'eaten',
    itemIds: [1],
    itemsById: {
      1: MealSummaryItemDraft(
        name: 'Rice',
        mealIngredientId: 1,
        plannedAmount: 100,
        reportedAmount: 100,
        amountLabel: 'g',
        netCarbsPerAmount: 0.2,
        consumedAmount: 150,
        consumedConfidence: 1,
        gramsPerAmount: 1,
      ),
    },
    extraItems: [],
  );
}

class _SavingRequestUseCase extends FinalizeMealSummaryUseCase {
  _SavingRequestUseCase(Ref ref, this.db) : super(ref: ref);
  final DatabaseImpl db;

  @override
  Future<bool> call(
    MealSummaryDraft draft, {
    MealSummarySaveMode mode = MealSummarySaveMode.finishMeal,
  }) async {
    await db.mealDao.writeMeal(
      1,
      MealCompanion(
        status: const Value('waiting-for-bolus'),
        addOnBolusContext: Value(_request.encode()),
      ),
    );
    return true;
  }
}

class _Launcher extends AapsLauncher {
  @override
  Future<AapsLaunchResult> openAaps() async => AapsLaunchResult.opened;
}
