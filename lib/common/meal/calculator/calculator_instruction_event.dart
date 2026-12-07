import '../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../../core/notifications/domain/events/meal_suggestion_notification.dart';
import '../../../core/notifications/domain/models/notification_event.dart';
import 'meal_calculator_request_controller.dart';

AapsBolusSuggestionNotificationEvent? calculatorInstructionEvent(
  NotificationEvent event,
) {
  if (event is AapsBolusSuggestionNotificationEvent) return event;
  if (event is! MealSuggestionNotificationEvent) return null;
  return AapsBolusSuggestionNotificationEvent(
    mealId: event.mealId,
    carbs: event.carbs,
    activityDoseSuggestion: event.activityDoseSuggestion,
    extendedCarbs: event.extendedCarbs,
    extendedCarbsAreAdditional: event.extendedCarbsAreAdditional,
    openMealRequestAt: event.openMealRequestAt,
    extendedCarbsDeliveryMode: event.extendedCarbsDeliveryMode,
    extendedCarbsDelayMinutes: event.extendedCarbsDelayMinutes,
    extendedCarbsDurationMinutes: event.extendedCarbsDurationMinutes,
  );
}

/// Registers the calculator instruction of a notification that was shown.
/// An instruction for the meal's open request is checked against that request
/// in the controller's queue, so one shown after the request ended or changed
/// cannot reopen or replace it.
Future<void> registerShownCalculatorInstruction(
  MealCalculatorRequestController controller,
  NotificationEvent event,
) async {
  final instruction = calculatorInstructionEvent(event);
  if (instruction == null ||
      (instruction.carbs == 0 && instruction.extendedCarbs == 0)) {
    return;
  }
  await controller.register(
    instruction,
    matchContext: instruction.extendedCarbsAreAdditional,
    expectedRequestAt: instruction.openMealRequestAt,
  );
}
