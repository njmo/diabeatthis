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
