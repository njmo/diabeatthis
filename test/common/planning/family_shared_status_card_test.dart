import 'package:diabeatthis/common/family_sync/presentation/family_active_meal_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_activity_log_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_plan_status_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_meal_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal/meal_add_on_progress.dart';
import 'package:diabeatthis/common/meal/meal_decision.dart';
import 'package:diabeatthis/common/meal/meal_progress_plan.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/meal_decision_answered_status.dart';
import 'package:diabeatthis/common/widgets/history_entry_row.dart';
import 'package:diabeatthis/common/widgets/meal_progress/meal_progress_steps.dart';
import 'package:diabeatthis/common/widgets/status_info_card.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/features/activity/common/controllers/activity_actions_controller.dart';
import 'package:diabeatthis/features/activity/data/models/activity_log_summary_data.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_activity_card.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_activity_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('caregiver shows future stages from the accepted meal decision', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FamilyActiveMealCard(
            name: 'Lunch',
            status: 'waiting-for-bolus',
            now: DateTime(2026, 11, 19, 12),
            decision: MealDecision.bolusWaitThenEat,
          ),
        ),
      ),
    );

    final plan = tester
        .widget<MealProgressSteps>(find.byType(MealProgressSteps))
        .plan;
    expect(plan.stages, [
      MealProgressStage.bolus,
      MealProgressStage.waiting,
      MealProgressStage.eating,
    ]);
    expect(plan.currentIndex, 0);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('caregiver card waits for the decision before guessing stages', (
    tester,
  ) async {
    Widget card({required bool loading}) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: FamilyActiveMealCard(
          name: 'Lunch',
          status: 'bolused-waiting',
          now: DateTime(2026, 11, 19, 12),
          decisionLoading: loading,
          decision: loading ? null : MealDecision.bolusAndEatNow,
          history: const ['waiting-for-bolus', 'bolused-waiting'],
        ),
      ),
    );

    await tester.pumpWidget(card(loading: true));
    expect(find.byType(MealProgressSteps), findsNothing);

    await tester.pumpWidget(card(loading: false));
    final plan = tester
        .widget<MealProgressSteps>(find.byType(MealProgressSteps))
        .plan;
    expect(plan.stages, [MealProgressStage.bolus, MealProgressStage.eating]);
  });

  for (final (original, stages, bolusIndex) in [
    (
      'eating-then-bolus',
      [
        MealProgressStage.eating,
        MealProgressStage.bolus,
        MealProgressStage.extra,
      ],
      1,
    ),
    (
      'bolused-eating',
      [
        MealProgressStage.bolus,
        MealProgressStage.eating,
        MealProgressStage.bolus,
        MealProgressStage.extra,
      ],
      2,
    ),
    (
      'waited-eating',
      [
        MealProgressStage.bolus,
        MealProgressStage.waiting,
        MealProgressStage.eating,
        MealProgressStage.bolus,
        MealProgressStage.extra,
      ],
      3,
    ),
  ]) {
    for (final awaiting in [true, false]) {
      testWidgets('caregiver mirrors extra for $original, awaiting=$awaiting', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyActiveMealCard(
                name: 'Lunch',
                status: 'eating-extra',
                addOn: (
                  originalStatus: original,
                  awaitingBolus: awaiting,
                  additionalServing: true,
                  bolusBeforeExtra: true,
                ),
                now: DateTime(2026, 11, 19, 12),
                history: [original, 'eating-extra'],
              ),
            ),
          ),
        );
        final plan = tester
            .widget<MealProgressSteps>(find.byType(MealProgressSteps))
            .plan;
        expect(plan.stages, stages);
        expect(plan.currentIndex, awaiting ? bolusIndex : stages.length - 1);
        expect(plan.isComplete(bolusIndex), !awaiting);
      });
    }
  }

  for (final (original, stageCount) in [
    ('bolused-eating', 3),
    ('waited-eating', 4),
  ]) {
    testWidgets('caregiver shows extra without a second bolus for $original', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FamilyActiveMealCard(
              name: 'Lunch',
              status: 'eating-extra',
              addOn: (
                originalStatus: original,
                awaitingBolus: false,
                additionalServing: true,
                bolusBeforeExtra: false,
              ),
              now: DateTime(2026, 11, 19, 12),
            ),
          ),
        ),
      );
      final plan = tester
          .widget<MealProgressSteps>(find.byType(MealProgressSteps))
          .plan;
      expect(plan.stages, hasLength(stageCount));
      expect(
        plan.stages.where((stage) => stage == MealProgressStage.bolus),
        hasLength(1),
      );
      expect(plan.currentIndex, stageCount - 1);
    });
  }

  for (final payload in [null, 'broken JSON']) {
    testWidgets(
      'unknown extra progress does not mark bolus completed ($payload)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyActiveMealCard(
                name: 'Lunch',
                status: 'eating-extra',
                addOn: readMirroredAddOnProgress(payload),
                now: DateTime(2026, 11, 19, 12),
                decision: MealDecision.eatNowBolusLater,
              ),
            ),
          ),
        );
        final plan = tester
            .widget<MealProgressSteps>(find.byType(MealProgressSteps))
            .plan;
        expect(plan.stages, [MealProgressStage.extra]);
        expect(plan.currentIndex, 0);
        expect(plan.isComplete(0), isFalse);
      },
    );
  }

  testWidgets('caregiver status and retry are inside the compact meal tile', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FamilyPlannedMealCard(
            compact: true,
            meal: Meal(
              id: 1,
              name: 'Lunch',
              status: 'planned',
              plannedAt: DateTime(2026, 11, 19, 12),
            ),
            locked: false,
            onOpen: () {},
            onRetry: () => retries++,
            decisionAction: const MealDecisionAnsweredStatus(isTimedOut: true),
          ),
        ),
      ),
    );

    final tile = find.byType(ListTile);
    final timeout = find.descendant(
      of: tile,
      matching: find.text('Time limit exceeded'),
    );
    expect(timeout, findsOneWidget);
    expect(tester.getRect(tile).contains(tester.getCenter(timeout)), isTrue);
    final retry = find.descendant(
      of: tile,
      matching: find.byIcon(Icons.refresh),
    );
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mirrored activity notes stay inside the history row', (
    tester,
  ) async {
    final now = DateTime(2026, 11, 19, 12);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FamilyActivityLogCard(
              activity: ActivityLogSummaryData(
                id: 7,
                activityId: 1,
                activityName: 'Walking',
                startedAt: now.subtract(const Duration(minutes: 30)),
                endedAt: now,
                durationMinutes: 30,
                notes: 'Park route',
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(HistoryEntryRow),
        matching: find.text('Park route'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'pending start uses child card without pretending monitoring started or exposing technical data',
    (tester) async {
      final plan = <String, dynamic>{
        'id': 'request',
        'type': 'startActivity',
        'status': 'pending',
        'targetId': null,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
        'base': [],
        'values': {
          'activityId': null,
          'activity': {'name': 'Walking', 'durationMinutes': 30},
          'startedAt': DateTime.now().millisecondsSinceEpoch,
        },
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activityActionsControllerProvider.overrideWith(
              () => throw StateError('No child actions'),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyPlanStatusCard(plan: plan, onRetry: null),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DashboardActivityCard), findsOneWidget);
      expect(find.byType(StatusInfoCard), findsOneWidget);
      expect(find.byType(DashboardActivityProgress), findsNothing);
      expect(find.text('Walking'), findsOneWidget);
      final language = AppLocalizations.of(
        tester.element(find.byType(FamilyPlanStatusCard)),
      );
      expect(find.text(language.familyWaitingForStart), findsOneWidget);
      expect(find.text(language.familyPlanBefore), findsNothing);
      expect(find.text(language.familyPlanProposal), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  test('canonical result replaces pending card without duplicate', () {
    final plan = <String, dynamic>{
      'type': 'startActivity',
      'status': 'pending',
      'targetId': null,
      'resultId': 7,
    };
    expect(showFamilyPlanStatus(plan, []), isTrue);
    expect(
      showFamilyPlanStatus(plan, [
        {'kind': 'activityLogs', 'id': '7', 'deleted': false},
      ]),
      isFalse,
    );
  });
  testWidgets(
    'mirrored running log uses the actual child dashboard card with no local actions',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activityActionsControllerProvider.overrideWith(
              () => throw StateError('No child actions'),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyActivityLogCard(
                activity: ActivityLogSummaryData(
                  id: 7,
                  activityId: 1,
                  activityName: 'Walking',
                  startedAt: DateTime.now().subtract(
                    const Duration(minutes: 2),
                  ),
                  endedAt: null,
                  durationMinutes: 30,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DashboardActivityCard), findsOneWidget);
      expect(find.byType(DashboardActivityProgress), findsOneWidget);
      expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
