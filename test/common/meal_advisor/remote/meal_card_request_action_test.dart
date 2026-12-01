import 'package:diabeatthis/common/family_sync/presentation/family_planned_meal_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences_provider.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/child_meal_decision_meal_action.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/meal_decision_remote_meal_action.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('meal card actions stay empty without a remote request', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mealDecisionPreferencesProvider.overrideWithValue(
            const MealDecisionPreferences(
              method: MealDecisionMethod.caregiver,
              caregiverResponsesEnabled: true,
            ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: Column(
              children: [
                ChildMealDecisionMealAction(mealId: 1),
                MealDecisionRemoteMealAction(mealId: 1),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('the meal card exposes its decision without opening details', (
    tester,
  ) async {
    var opened = false;
    var openedDetails = false;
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
            locked: false,
            onOpen: () => openedDetails = true,
            decisionAction: TextButton(
              onPressed: () => opened = true,
              child: const Text('Waiting for your decision'),
            ),
          ),
        ),
      ),
    );
    expect(
      find.text('Waiting for your decision').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('Waiting for your decision'));
    expect(opened, isTrue);
    expect(openedDetails, isFalse);
  });
}
