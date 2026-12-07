import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_completion_request_event.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'package:flutter_test/flutter_test.dart';

MealAddOnBolusContext _request({
  int requestedCarbs = 0,
  int requestedExtendedCarbs = 15,
  bool awaitingBolus = false,
  bool extendedCarbsConfirmed = false,
}) => MealAddOnBolusContext(
  originalStatus: 'eating',
  eatingStartedAt: DateTime(2026, 12, 7, 12),
  requestedAt: DateTime(2026, 12, 7, 12, 30),
  coveredCarbs: 40,
  statusCoveredCarbs: 40,
  reportedExtendedCarbs: 0,
  requestedCarbs: requestedCarbs,
  requestedExtendedCarbs: requestedExtendedCarbs,
  awaitingBolus: awaitingBolus,
  bolusConfirmed: true,
  extendedCarbsConfirmed: extendedCarbsConfirmed,
);

void main() {
  const configured = ExtendedCarbsScheduleSettings(
    deliveryMode: ExtendedCarbsDeliveryMode.extraBolus,
    delayMinutes: 30,
    durationMinutes: 180,
  );

  test('pending eCarbs use the configured post-meal schedule, never the '
      "meal advice's", () {
    final event = mealCompletionRequestEvent(
      mealId: 7,
      request: _request(),
      configuredSchedule: configured,
    )!;

    expect(event.mealId, 7);
    expect(event.carbs, 0);
    expect(event.extendedCarbs, 15);
    expect(event.extendedCarbsAreAdditional, isTrue);
    expect(event.openMealRequestAt, DateTime(2026, 12, 7, 12, 30));
    // Post-meal eCarbs are always entered as eCarbs, even when the user
    // prefers an extra bolus for the meal's own suggestion.
    expect(
      event.extendedCarbsDeliveryMode,
      ExtendedCarbsDeliveryMode.extendedCarbs,
    );
    expect(event.extendedCarbsDelayMinutes, 30);
    expect(event.extendedCarbsDurationMinutes, 180);
  });

  test('confirmed eCarbs are not requested again with the remaining carbs', () {
    final event = mealCompletionRequestEvent(
      mealId: 7,
      request: _request(
        requestedCarbs: 12,
        awaitingBolus: true,
        extendedCarbsConfirmed: true,
      ),
      configuredSchedule: configured,
    )!;

    expect(event.carbs, 12);
    expect(event.extendedCarbs, 0);
  });

  test('nothing is requested once carbs and eCarbs are covered', () {
    expect(
      mealCompletionRequestEvent(
        mealId: 7,
        request: _request(extendedCarbsConfirmed: true),
        configuredSchedule: configured,
      ),
      isNull,
    );
    expect(
      mealCompletionRequestEvent(
        mealId: 7,
        request: _request(requestedExtendedCarbs: 0),
        configuredSchedule: configured,
      ),
      isNull,
    );
  });
}
