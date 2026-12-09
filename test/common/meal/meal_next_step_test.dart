import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_next_step.dart';
import 'package:flutter_test/flutter_test.dart';

MealAddOnBolusContext _request({
  int requestedCarbs = 12,
  int requestedExtendedCarbs = 15,
  bool awaitingBolus = true,
  bool extendedCarbsConfirmed = false,
  bool? additionalServing,
}) => MealAddOnBolusContext(
  originalStatus: 'eating-then-bolus',
  additionalServing: additionalServing,
  eatingStartedAt: DateTime(2026, 12, 7, 12),
  requestedAt: DateTime(2026, 12, 7, 12, 30),
  coveredCarbs: 40,
  statusCoveredCarbs: 40,
  reportedExtendedCarbs: 0,
  requestedCarbs: requestedCarbs,
  requestedExtendedCarbs: requestedExtendedCarbs,
  awaitingBolus: awaitingBolus,
  bolusConfirmed: !awaitingBolus,
  extendedCarbsConfirmed: extendedCarbsConfirmed,
);

void main() {
  group('a meal waiting for its request', () {
    test('asks for carbs and eCarbs together while both are missing', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(),
      )!;

      expect(step.action, MealNextAction.enterCarbsAndExtendedCarbs);
      expect(step.carbs, 12);
      expect(step.extendedCarbs, 15);
      expect(step.bolusPending, isTrue);
      expect(step.extendedCarbsPending, isTrue);
      expect(step.canContinueWithoutLink, isFalse);
    });

    test('asks only for eCarbs once the bolus is recognised', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(awaitingBolus: false),
      )!;

      expect(step.action, MealNextAction.enterExtendedCarbs);
      expect(step.carbs, isNull);
      expect(step.extendedCarbs, 15);
      expect(step.bolusPending, isFalse);
      expect(step.canSkipExtendedCarbs, isTrue);
      // Unentered eCarbs are skipped only through the explicit choice.
      expect(step.canContinueWithoutLink, isFalse);
    });

    test('asks only for carbs once the eCarbs are confirmed', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(extendedCarbsConfirmed: true),
      )!;

      expect(step.action, MealNextAction.enterCarbs);
      expect(step.carbs, 12);
      expect(step.extendedCarbs, isNull);
      expect(step.canSkipExtendedCarbs, isFalse);
    });

    test('a request with nothing left to enter asks to check, not done', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(awaitingBolus: false, extendedCarbsConfirmed: true),
      )!;

      expect(step.action, MealNextAction.check);
      expect(step.canContinueWithoutLink, isTrue);
    });

    test('a seen entry for a request with nothing left offers continuing', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(awaitingBolus: false, extendedCarbsConfirmed: true),
        calculatorEntrySeen: true,
      )!;

      expect(step.action, MealNextAction.confirmCalculatorEntry);
      expect(step.canContinueWithoutLink, isTrue);
    });

    test('the first request before eating has no amounts to show', () {
      final step = mealNextStep(status: 'waiting-for-bolus')!;

      expect(step.action, MealNextAction.enterCalculator);
      expect(step.carbs, isNull);
      expect(step.extendedCarbs, isNull);
      expect(step.canContinueWithoutLink, isTrue);
    });

    test('an unlinked calculator entry asks to confirm the bolus', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        calculatorEntrySeen: true,
      )!;

      expect(step.action, MealNextAction.confirmCalculatorEntry);
      expect(step.canContinueWithoutLink, isTrue);
    });

    test('a seen calculator entry does not hide the missing eCarbs', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(awaitingBolus: false),
        calculatorEntrySeen: true,
      )!;

      expect(step.action, MealNextAction.enterExtendedCarbs);
    });

    test('a seen entry does not replace the bolus the request awaits', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(extendedCarbsConfirmed: true),
        calculatorEntrySeen: true,
      )!;

      expect(step.action, MealNextAction.enterCarbs);
      expect(step.canContinueWithoutLink, isFalse);
    });

    test('an additional serving waiting for its bolus asks for the entry', () {
      final step = mealNextStep(
        status: 'eating-extra',
        request: _request(
          extendedCarbsConfirmed: true,
          additionalServing: true,
        ),
        waitingForExtraBolus: true,
      )!;

      expect(step.action, MealNextAction.enterCarbs);
      expect(step.carbs, 12);
      expect(step.canContinueWithoutLink, isFalse);
    });
  });

  test('a wait held by the first eCarbs asks for them, with a skip', () {
    final step = mealNextStep(
      status: 'bolused-waiting',
      waitHeldByExtendedCarbs: true,
    )!;

    expect(step.action, MealNextAction.enterExtendedCarbs);
    expect(step.extendedCarbs, isNull);
    expect(step.canStartEatingWithoutExtendedCarbs, isTrue);
  });

  group('amounts already entered and still to enter', () {
    const firstRequest = (
      carbs: 40,
      extendedCarbs: 15,
      enteredCarbs: 0,
      enteredExtendedCarbs: 0,
      carbsOwnershipKnown: true,
    );

    test('the first request shows its grams while nothing is entered', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        firstRequest: firstRequest,
      )!;

      expect(step.action, MealNextAction.enterCalculator);
      expect(step.carbs, 40);
      expect(step.extendedCarbs, 15);
      expect(step.enteredCarbs, isNull);
      expect(step.enteredExtendedCarbs, isNull);
    });

    test('owned partial carbs show what is in and what is still missing', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        firstRequest: (
          carbs: 40,
          extendedCarbs: 15,
          enteredCarbs: 25,
          enteredExtendedCarbs: 0,
          carbsOwnershipKnown: true,
        ),
      )!;

      expect(step.action, MealNextAction.enterCalculator);
      expect(step.enteredCarbs, 25);
      expect(step.carbs, 15);
      expect(step.carbsPartlyEntered, isTrue);
    });

    test('an entry seen only with other meals\' carbs still asks for more', () {
      // The seen entry reaches the request only by counting another meal's.
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        calculatorEntrySeen: true,
        firstRequest: (
          carbs: 40,
          extendedCarbs: 0,
          enteredCarbs: 25,
          enteredExtendedCarbs: 0,
          carbsOwnershipKnown: true,
        ),
      )!;

      expect(step.action, MealNextAction.enterCalculator);
      expect(step.carbs, 15);
    });

    test('an entry seen only through another meal\'s carbs asks for all', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        calculatorEntrySeen: true,
        firstRequest: (
          carbs: 40,
          extendedCarbs: 0,
          enteredCarbs: 0,
          enteredExtendedCarbs: 0,
          carbsOwnershipKnown: true,
        ),
      )!;

      expect(step.action, MealNextAction.enterCalculator);
      expect(step.carbs, 40);
    });

    test('seen calculator carbs of unknown owner drop the chip', () {
      // Without the ownership read the sum may hold another meal's entry.
      for (final entered in [25, 40]) {
        final step = mealNextStep(
          status: 'waiting-for-bolus',
          calculatorEntrySeen: entered == 40,
          firstRequest: (
            carbs: 40,
            extendedCarbs: 15,
            enteredCarbs: entered,
            enteredExtendedCarbs: 5,
            carbsOwnershipKnown: false,
          ),
        )!;

        expect(step.carbs, isNull, reason: '$entered g');
        expect(step.enteredCarbs, isNull, reason: '$entered g');
        expect(step.enteredExtendedCarbs, 5, reason: '$entered g');
        expect(step.extendedCarbs, 10, reason: '$entered g');
      }
    });

    test('more grams than asked are capped at the request', () {
      final step = mealNextStep(
        status: 'bolused-waiting',
        waitHeldByExtendedCarbs: true,
        firstRequest: (
          carbs: 40,
          extendedCarbs: 15,
          enteredCarbs: 40,
          enteredExtendedCarbs: 20,
          carbsOwnershipKnown: true,
        ),
      )!;

      expect(step.enteredExtendedCarbs, 15);
      expect(step.extendedCarbs, isNull);
    });

    test('a wait held by eCarbs names them and the carbs already in', () {
      final step = mealNextStep(
        status: 'bolused-waiting',
        waitHeldByExtendedCarbs: true,
        firstRequest: firstRequest,
      )!;

      expect(step.action, MealNextAction.enterExtendedCarbs);
      expect(step.extendedCarbs, 15);
      expect(step.enteredCarbs, 40);
      expect(step.carbs, isNull);
    });

    test('a covered request keeps no carbs to show: they are remaining', () {
      // requestedCarbs is what is still missing, so it drops to zero once
      // the calculator entry covers it.
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(requestedCarbs: 0, awaitingBolus: false),
      )!;

      expect(step.carbs, isNull);
      expect(step.enteredCarbs, isNull);
      expect(step.extendedCarbs, 15);
    });

    test('confirmed eCarbs of a request show as entered', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(extendedCarbsConfirmed: true),
      )!;

      expect(step.carbs, 12);
      expect(step.enteredCarbs, isNull);
      expect(step.enteredExtendedCarbs, 15);
    });

    test('the first request is ignored once a later request is open', () {
      final step = mealNextStep(
        status: 'waiting-for-bolus',
        request: _request(),
        firstRequest: firstRequest,
      )!;

      expect(step.carbs, 12);
      expect(step.extendedCarbs, 15);
      expect(step.enteredCarbs, isNull);
    });
  });

  test('the remaining statuses map to one action', () {
    MealNextAction? action(String status) =>
        mealNextStep(status: status)?.action;

    expect(action('bolused-waiting'), MealNextAction.startEating);
    for (final status in [
      'eating',
      'eating-then-bolus',
      'bolused-eating',
      'waited-eating',
      'eating-extra',
    ]) {
      expect(action(status), MealNextAction.finishEating, reason: status);
    }
    for (final status in ['eaten', 'eaten-extra', 'eaten-bolused']) {
      expect(action(status), MealNextAction.confirmAmounts, reason: status);
    }
    expect(action('summarized'), MealNextAction.done);
    expect(action('planned'), isNull);
    expect(action('unknown-status'), MealNextAction.check);
  });
}
