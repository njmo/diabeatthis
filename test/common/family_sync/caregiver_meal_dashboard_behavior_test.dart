import 'package:diabeatthis/common/family_sync/family_meal_history_reader.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_meal_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/core/domain/model/meal_status_flow.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('planning filters dated and untimed meals in the local day', () {
    final day = DateTime(2026, 11, 27);
    Map<String, dynamic> row(
      int id, {
      DateTime? plannedAt,
      String? plannedDay,
      bool deleted = false,
    }) => {
      'kind': 'meals',
      'deleted': deleted,
      'payload': {
        'id': id,
        'name': 'Meal $id',
        'status': 'planned',
        'planned_at': plannedAt?.millisecondsSinceEpoch,
        'planned_day': plannedDay,
      },
    };
    final rows = [
      row(1, plannedAt: day.add(const Duration(hours: 10))),
      row(2, plannedDay: '2026-11-27'),
      row(3, plannedAt: day.add(const Duration(days: 1))),
      row(4, plannedDay: '2026-11-27', deleted: true),
      row(5, plannedAt: day.add(const Duration(hours: 8))),
    ];
    expect(
      familyPlanningMeals(
        rows,
        dashboardDay: day,
        newestFirst: false,
      ).map((meal) => meal.id),
      [2, 5, 1],
    );
    expect(
      familyPlanningMeals(rows, newestFirst: true).map((meal) => meal.id),
      [3, 1, 5, 2],
    );
  });

  testWidgets(
    'compact caregiver summary keeps pending state, monitoring and retry action',
    (tester) async {
      var opened = 0;
      var retried = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: FamilyPlannedMealCard(
                compact: true,
                meal: Meal(
                  id: 1,
                  name: 'Lunch',
                  status: 'eaten',
                  plannedAt: DateTime.now(),
                  carbs: 23,
                  insulin: 2,
                ),
                locked: true,
                monitoring: true,
                requestStatusLabel: 'Pending change',
                decisionAction: const Text('Meal request'),
                onOpen: () => opened++,
                onRetry: () => retried++,
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('Pending change'), findsOneWidget);
      expect(find.textContaining('23g WW'), findsOneWidget);
      expect(find.byIcon(Icons.monitor_heart_outlined), findsOneWidget);
      expect(find.text('Meal request'), findsOneWidget);
      await tester.tap(find.text('Lunch'));
      expect(opened, 1);
      await tester.tap(find.text('Review and retry'));
      expect(retried, 1);
      expect(tester.takeException(), isNull);
    },
  );
  test('dashboard excludes terminal meals and preserves actionable states', () {
    for (final status in ['interrupted', 'skipped', 'summarized', 'unknown']) {
      expect(mealStatusAppearsOnDashboard(status), isFalse, reason: status);
    }
    for (final status in [
      'planned',
      'eaten',
      'eaten-extra',
      'eaten-bolused',
      ...mealStatusesBlockingAnotherMealActivation,
    ]) {
      expect(mealStatusAppearsOnDashboard(status), isTrue, reason: status);
    }
  });

  for (final monitoring in [false, true]) {
    testWidgets(
      'caregiver card opens preview directly: monitored=$monitoring',
      (tester) async {
        var opened = 0;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyPlannedMealCard(
                meal: Meal(
                  id: 1,
                  name: 'Lunch',
                  status: 'planned',
                  plannedAt: DateTime.now(),
                ),
                locked: monitoring,
                monitoring: monitoring,
                onOpen: () => opened++,
              ),
            ),
          ),
        );
        expect(find.byType(ExpansionTile), findsNothing);
        await tester.tap(find.text('Lunch'));
        expect(opened, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
