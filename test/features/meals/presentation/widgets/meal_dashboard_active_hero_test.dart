import 'dart:async';

import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_entries_provider.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_progress_plan.dart';
import 'package:diabeatthis/common/monitoring/meal_wait_status.dart';
import 'package:diabeatthis/common/widgets/meal_progress/active_meal_progress_card.dart';
import 'package:diabeatthis/common/widgets/meal_progress/meal_interruption_dialog.dart';
import 'package:diabeatthis/core/data/provider/parent_controller_provider.dart';
import 'package:diabeatthis/core/domain/model/bolus_wizard.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/meal_advisor_result_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_activation_guard_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_add_on_bolus_context_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_calculator_entry_candidates_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_progress_plan_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_status_history_provider.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_list_today.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../foreground/tasks/meal_monitor_test.dart'
    show testBolusCalculatorResult;
import '../../../../helpers/localized_material_app.dart';

void main() {
  setUp(() => LanguageStrings.setSelectedLocale(const Locale('pl')));
  tearDown(() => LanguageStrings.setSelectedLocale(null));

  final now = DateTime(2026, 11, 1, 12);
  const summaryStatuses = ['eaten', 'eaten-extra', 'eaten-bolused'];
  const activeStatuses = [
    'waiting-for-bolus',
    'bolused-waiting',
    'eating',
    'eating-extra',
    'eating-then-bolus',
    'waited-eating',
    'bolused-eating',
  ];

  Future<void> showMeals(
    WidgetTester tester, {
    required List<Meal> meals,
    Meal? blockingMeal,
    Future<Set<int>>? calculatorEntries,
    MealAddOnBolusContext? request,
    bool requestLoading = false,
    bool requestFailsAfterwards = false,
    MealWaitStatus? wait,
    List<MealCalculatorEntryCandidate> candidates = const [],
  }) async {
    final active = blockingMeal ?? firstMealBlockingActivation(meals);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          parentModeProvider.overrideWithValue(false),
          if (calculatorEntries != null)
            mealCalculatorEntriesProvider.overrideWith(
              (ref) => calculatorEntries,
            ),
          timeNowProvider.overrideWithValue(AsyncData(now)),
          if (wait != null)
            mealWaitStatusProvider.overrideWith((ref) async => wait),
          anyMealBlockingActivationProvider.overrideWith(
            (ref) => Stream.value(blockingMeal),
          ),
          dashboardMealsProvider.overrideWith((ref) => Stream.value(meals)),
          if (active != null) ...[
            mealCalculatorEntryCandidatesProvider(
              active.id,
            ).overrideWith((ref) async => candidates),
            mealAddOnBolusContextProvider(active.id).overrideWith(
              (ref) => requestLoading
                  ? const Stream<MealAddOnBolusContext?>.empty()
                  : requestFailsAfterwards
                  ? Stream<MealAddOnBolusContext?>.multi((stream) {
                      stream
                        ..add(request)
                        ..addError(StateError('read failed'));
                    })
                  : Stream.value(request),
            ),
            mealProgressPlanProvider(active).overrideWithValue(
              AsyncData(
                mealProgressPlanForStatus(active.status, addOn: request),
              ),
            ),
            getMealAdviceProvider(
              active,
            ).overrideWithValue(const AsyncData(null)),
            mealStatusStartedAtProvider(
              MealStatusStartedAtRequest(
                mealId: active.id,
                status: 'bolused-waiting',
              ),
            ).overrideWithValue(const AsyncData(null)),
          ],
        ],
        child: localizedMaterialApp(
          home: const Scaffold(
            body: SingleChildScrollView(child: MealListToday()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'recorded calculator replaces its launch action with manual confirmation',
    (tester) async {
      final calculatorEntries = Completer<Set<int>>();
      await showMeals(
        tester,
        meals: [
          Meal(
            id: 7,
            name: 'Dinner',
            status: 'waiting-for-bolus',
            plannedAt: now,
          ),
        ],
        calculatorEntries: calculatorEntries.future,
      );
      expect(
        find.widgetWithText(FilledButton, lang.mealProgressOpenCalculator),
        findsOneWidget,
      );
      expect(find.text(lang.mealNextStepEnterCalculator), findsOneWidget);

      calculatorEntries.complete({7});
      await tester.pumpAndSettle();
      expect(find.text(lang.mealProgressOpenCalculator), findsNothing);
      expect(find.text(lang.mealNextStepEnterCalculator), findsNothing);
      expect(
        find.text(lang.mealNextStepConfirmCalculatorEntry),
        findsOneWidget,
      );
      final confirmation = find.widgetWithText(
        FilledButton,
        lang.mealLinkCalculatorEntryMain,
      );
      expect(confirmation, findsOneWidget);
      await tester.ensureVisible(confirmation);
      await tester.tap(confirmation);
      await tester.pumpAndSettle();
      expect(find.text(lang.mealLinkCalculatorEntryTitle), findsOneWidget);
      await tester.tap(find.text(lang.mealLinkCalculatorEntryWithout));
      await tester.pumpAndSettle();
      expect(
        find.text(lang.mealProgressContinueWithoutBolusLinkBody),
        findsOneWidget,
      );
      await tester.tap(find.text(lang.commonCancel));
      await tester.pumpAndSettle();
      expect(confirmation, findsOneWidget);
    },
  );

  MealAddOnBolusContext request({
    bool awaitingBolus = true,
    bool extendedCarbsConfirmed = false,
  }) => MealAddOnBolusContext(
    originalStatus: 'eating-then-bolus',
    eatingStartedAt: now.subtract(const Duration(minutes: 40)),
    requestedAt: now.subtract(const Duration(minutes: 5)),
    coveredCarbs: 40,
    statusCoveredCarbs: 40,
    reportedExtendedCarbs: 0,
    requestedCarbs: 12,
    requestedExtendedCarbs: 15,
    awaitingBolus: awaitingBolus,
    bolusConfirmed: !awaitingBolus,
    extendedCarbsConfirmed: extendedCarbsConfirmed,
  );

  Meal waitingMeal() =>
      Meal(id: 7, name: 'Dinner', status: 'waiting-for-bolus', plannedAt: now);

  group('next step on the active meal card', () {
    testWidgets('names both entries while the request awaits both', (
      tester,
    ) async {
      await showMeals(tester, meals: [waitingMeal()], request: request());

      expect(find.text(lang.mealNextStepEnterInCalculator), findsOneWidget);
      expect(find.text(lang.mealNextStepCarbs(12)), findsOneWidget);
      expect(find.text(lang.mealNextStepExtendedCarbs(15)), findsOneWidget);
      expect(find.text(lang.mealFinishWithoutExtendedCarbs), findsNothing);
      expect(find.text(lang.mealLinkCalculatorEntryAction), findsNothing);
    });

    testWidgets('only eCarbs left: says so and offers the explicit skip', (
      tester,
    ) async {
      await showMeals(
        tester,
        meals: [waitingMeal()],
        request: request(awaitingBolus: false),
      );

      expect(find.text(lang.mealProgressNowWaitingForExtendedCarbs), findsOne);
      expect(find.text(lang.mealStatusWaitingForBolus), findsNothing);
      expect(find.text(lang.mealNextStepEnterExtendedCarbs), findsOne);
      expect(find.text(lang.mealNextStepExtendedCarbs(15)), findsOne);
      expect(find.text(lang.mealNextStepCarbs(12)), findsNothing);
      expect(find.text(lang.mealFinishWithoutExtendedCarbs), findsOne);
      expect(find.text(lang.mealLinkCalculatorEntryAction), findsNothing);
    });

    testWidgets('the first request lets the child pick the AAPS entry', (
      tester,
    ) async {
      BolusWizard wizard(String id, double carbs, double insulin) =>
          BolusWizard(
            nightscoutObjectId: null,
            localId: id,
            createdAt: now.subtract(const Duration(minutes: 10)),
            date: null,
            glucose: 120,
            units: 'mg/dl',
            notes: null,
            calculatorResult: testBolusCalculatorResult(
              carbs: carbs,
              totalInsulin: insulin,
            ),
          );
      await showMeals(
        tester,
        meals: [waitingMeal()],
        candidates: [
          (wizard: wizard('w1', 40, 2.5), linkedElsewhere: false),
          (wizard: wizard('w2', 20, 1), linkedElsewhere: true),
        ],
      );

      final action = find.text(lang.mealLinkCalculatorEntryAction);
      expect(action, findsOneWidget);
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(
        find.text(lang.mealLinkCalculatorEntryAmounts('40', '2,5')),
        findsOne,
      );
      expect(find.text(lang.mealLinkCalculatorEntryLinkedElsewhere), findsOne);
      final taken = tester.widget<ListTile>(
        find.ancestor(
          of: find.text(lang.mealLinkCalculatorEntryAmounts('20', '1')),
          matching: find.byType(ListTile),
        ),
      );
      expect(taken.enabled, isFalse);

      // Choosing an entry asks whether its bolus was delivered.
      await tester.tap(
        find.text(lang.mealLinkCalculatorEntryAmounts('40', '2,5')),
      );
      await tester.pumpAndSettle();
      expect(find.text(lang.mealLinkCalculatorEntryConfirmTitle), findsOne);
      await tester.tap(find.text(lang.commonCancel));
      await tester.pumpAndSettle();
      expect(find.text(lang.mealLinkCalculatorEntryTitle), findsOne);

      await tester.tap(find.text(lang.mealLinkCalculatorEntryWithout));
      await tester.pumpAndSettle();
      expect(
        find.text(lang.mealProgressContinueWithoutBolusLinkBody),
        findsOneWidget,
      );
    });

    testWidgets('a request still loading is not read as the first request', (
      tester,
    ) async {
      await showMeals(tester, meals: [waitingMeal()], requestLoading: true);

      expect(find.text(lang.mealLinkCalculatorEntryAction), findsNothing);
      expect(find.text(lang.mealNextStepEnterCalculator), findsNothing);
    });

    testWidgets('a failed request read after a value asks to check', (
      tester,
    ) async {
      await showMeals(
        tester,
        meals: [waitingMeal()],
        request: request(),
        requestFailsAfterwards: true,
      );

      expect(find.text(lang.mealNextStepCheck), findsOneWidget);
      expect(find.text(lang.mealLinkCalculatorEntryAction), findsNothing);
    });

    testWidgets('says that the waiting meal holds back the planned one', (
      tester,
    ) async {
      await showMeals(
        tester,
        meals: [
          waitingMeal(),
          Meal(
            id: 8,
            name: 'Supper',
            status: 'planned',
            plannedAt: now.add(const Duration(hours: 6)),
          ),
        ],
        request: request(awaitingBolus: false),
      );

      expect(find.text(lang.mealNextStepBlocksNextMeal), findsOneWidget);
    });

    for (final requestLoading in [false, true]) {
      testWidgets('a wait held by eCarbs offers starting without them openly'
          '${requestLoading ? ' while the request still loads' : ''}', (
        tester,
      ) async {
        await showMeals(
          tester,
          requestLoading: requestLoading,
          meals: [
            Meal(
              id: 7,
              name: 'Dinner',
              status: 'bolused-waiting',
              plannedAt: now,
            ),
          ],
          wait: (
            mealId: 7,
            startedAt: now.subtract(const Duration(minutes: 30)),
            deadline: now.subtract(const Duration(minutes: 5)),
            waitingForExtendedCarbs: true,
          ),
        );

        expect(find.text(lang.mealNextStepEnterExtendedCarbs), findsOneWidget);
        // The main button would only start eating after a skip.
        expect(find.text(lang.mealStatusStartEating), findsNothing);
        final action = find.text(lang.mealStartEatingWithoutExtendedCarbs);
        expect(action, findsOneWidget);
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text(lang.mealSkipExtendedCarbsBody), findsOneWidget);
      });
    }
  });

  ListTile mealTile(WidgetTester tester, String name) =>
      tester.widget<ListTile>(
        find.ancestor(of: find.text(name), matching: find.byType(ListTile)),
      );

  testWidgets(
    'plans never become a hero and the nearest plan is the first ordinary row',
    (tester) async {
      await showMeals(
        tester,
        meals: [
          Meal(
            id: 3,
            name: 'Tomorrow',
            status: 'planned',
            plannedAt: DateTime(2026, 11, 2, 8),
          ),
          Meal(
            id: 2,
            name: 'Later today',
            status: 'planned',
            plannedAt: DateTime(2026, 11, 1, 20),
          ),
          Meal(
            id: 1,
            name: 'Nearest plan',
            status: 'planned',
            plannedAt: DateTime(2026, 11, 1, 13),
          ),
        ],
      );
      expect(find.byType(ActiveMealProgressCard), findsNothing);
      expect(find.text('Aktualny posiłek'), findsNothing);
      expect(
        tester
            .widgetList<ListTile>(find.byType(ListTile))
            .map((tile) => (tile.title as Text).data),
        ['Nearest plan', 'Later today', 'Tomorrow'],
      );
      expect(mealTile(tester, 'Nearest plan').onTap, isNotNull);
    },
  );

  for (final status in summaryStatuses) {
    testWidgets(
      '$status remains accessible without a hero or current heading',
      (tester) async {
        await showMeals(
          tester,
          meals: [
            Meal(id: 1, name: 'Ready meal', status: status, plannedAt: now),
          ],
        );
        expect(find.byType(ActiveMealProgressCard), findsNothing);
        expect(find.text('Aktualny posiłek'), findsNothing);
        final tile = mealTile(tester, 'Ready meal');
        expect(tile.enabled, isTrue);
        expect(tile.onTap, isNotNull);
      },
    );
  }

  for (final status in activeStatuses) {
    testWidgets(
      'only $status is a hero while older summaries stay ordinary and accessible',
      (tester) async {
        final active = Meal(
          id: 9,
          name: 'Previous day active',
          status: status,
          plannedAt: now.subtract(const Duration(days: 1)),
        );
        await showMeals(
          tester,
          blockingMeal: active,
          meals: [
            for (var index = 0; index < summaryStatuses.length; index++)
              Meal(
                id: index + 1,
                name: 'Summary $index',
                status: summaryStatuses[index],
                plannedAt: now.subtract(const Duration(days: 2)),
              ),
            Meal(
              id: 10,
              name: 'Next plan',
              status: 'planned',
              plannedAt: now.add(const Duration(hours: 1)),
            ),
          ],
        );
        expect(find.byType(ActiveMealProgressCard), findsOneWidget);
        expect(find.text('Aktualny posiłek'), findsOneWidget);
        expect(
          tester
              .widget<ActiveMealProgressCard>(
                find.byType(ActiveMealProgressCard),
              )
              .name,
          'Previous day active',
        );
        expect(
          tester.getTopLeft(find.text('Previous day active')).dy,
          lessThan(tester.getTopLeft(find.text('Summary 0')).dy),
        );
        for (var index = 0; index < summaryStatuses.length; index++) {
          final summary = mealTile(tester, 'Summary $index');
          expect(summary.enabled, isTrue);
          expect(summary.onTap, isNotNull);
        }
        expect(mealTile(tester, 'Next plan').enabled, isFalse);
      },
    );
  }

  for (final canFinishEating in [false, true]) {
    testWidgets(
      'interruption instructions match the available finish action: $canFinishEating',
      (tester) async {
        await tester.pumpWidget(
          localizedMaterialApp(
            home: Scaffold(
              body: MealInterruptionDialog(canFinishEating: canFinishEating),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Przerwij'), findsOneWidget);
        expect(find.text('Anuluj'), findsOneWidget);
        expect(
          find.text('Skończyłem jeść'),
          canFinishEating ? findsOneWidget : findsNothing,
        );
        const preservation =
            'Posiłek zniknie z aktywnych. Historia i zapis bolusa pozostaną zachowane.';
        expect(
          find.text(
            canFinishEating
                ? '$preservation Jeśli skończyłeś jeść, także tylko część porcji, wybierz podsumowanie.'
                : preservation,
          ),
          findsOneWidget,
        );
      },
    );
  }
}
