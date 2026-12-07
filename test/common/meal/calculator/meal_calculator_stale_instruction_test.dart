import 'package:diabeatthis/common/meal/calculator/calculator_instruction_event.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_decision.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/domain/events/meal_suggestion_notification.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final requestedAt = DateTime(2026, 12, 7, 12, 30);
  late MealAddOnBolusContext? context;
  late MealCalculatorRequestController calculator;

  MealAddOnBolusContext request({bool confirmed = false}) =>
      MealAddOnBolusContext(
        originalStatus: 'eating',
        eatingStartedAt: DateTime(2026, 12, 7, 12),
        requestedAt: requestedAt,
        coveredCarbs: 40,
        statusCoveredCarbs: 40,
        reportedExtendedCarbs: 0,
        requestedCarbs: 0,
        requestedExtendedCarbs: 10,
        awaitingBolus: false,
        bolusConfirmed: true,
        extendedCarbsConfirmed: confirmed,
      );

  const instruction = AapsBolusSuggestionNotificationEvent(
    mealId: 1,
    carbs: 0,
    extendedCarbs: 10,
    extendedCarbsAreAdditional: true,
    extendedCarbsDelayMinutes: 45,
    extendedCarbsDurationMinutes: 120,
  );

  setUp(() {
    context = request();
    calculator = MealCalculatorRequestController(
      store: MemoryMealCalculatorRequestStore(),
      now: () => requestedAt.add(const Duration(minutes: 1)),
      readContext: (_) async => context,
      projectExtendedConfirmation: (_, _, _, _) async {},
      publishWindow: (_, _) async {},
      onError: (error, stack) => Error.throwWithStackTrace(error, stack),
    );
  });
  tearDown(() => calculator.dispose());

  test('an instruction matching the open request is registered', () async {
    await calculator.register(
      instruction,
      matchContext: true,
      expectedRequestAt: DateTime(2026, 12, 7, 12, 30),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
  });

  test('an instruction from before the eCarbs were confirmed does not ask '
      'for them again', () async {
    // Same request, but its eCarbs were confirmed while the instruction was
    // waiting to be registered.
    context = request(confirmed: true);
    await calculator.register(
      instruction,
      matchContext: true,
      expectedRequestAt: DateTime(2026, 12, 7, 12, 30),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
  });

  test('an instruction for a request that ended is not registered', () async {
    context = null;
    await calculator.register(
      instruction,
      matchContext: true,
      expectedRequestAt: DateTime(2026, 12, 7, 12, 30),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
  });

  test('a notification for a request that ended while it was being shown '
      'does not reopen it', () async {
    context = null;
    await registerShownCalculatorInstruction(
      calculator,
      AapsBolusSuggestionNotificationEvent(
        mealId: 1,
        carbs: 0,
        extendedCarbs: 10,
        extendedCarbsAreAdditional: true,
        openMealRequestAt: DateTime(2026, 12, 7, 12, 30),
        extendedCarbsDelayMinutes: 45,
        extendedCarbsDurationMinutes: 120,
      ),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
  });

  test(
    'a shown summary instruction without a request is still registered',
    () async {
      context = null;
      await registerShownCalculatorInstruction(calculator, instruction);

      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
    },
  );

  test('an instruction for an earlier request is not given to a new one with '
      'the same amounts', () async {
    await calculator.register(
      instruction,
      matchContext: true,
      expectedRequestAt: requestedAt.subtract(const Duration(minutes: 20)),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
  });

  test(
    'a shown bolus reminder for an ended request does not reopen it',
    () async {
      context = null;
      await registerShownCalculatorInstruction(
        calculator,
        MealSuggestionNotificationEvent(
          mealId: 1,
          decision: MealDecision.bolus,
          carbs: 12,
          extendedCarbs: 10,
          extendedCarbsAreAdditional: true,
          openMealRequestAt: requestedAt,
          minutes: 0,
        ),
      );

      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
    },
  );

  test('a calculator opened for the first request before a later request '
      'began is not given to it', () async {
    // An instruction without a request time, from the meal's first request.
    const first = AapsBolusSuggestionNotificationEvent(
      mealId: 1,
      carbs: 30,
      extendedCarbs: 10,
      extendedCarbsDelayMinutes: 45,
      extendedCarbsDurationMinutes: 120,
    );
    await calculator.register(
      first,
      sessionId: 'pip-first',
      openedAt: requestedAt.subtract(const Duration(minutes: 20)),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
    expect(await calculator.requiredMealCarbs(1), isNull);
  });
}
