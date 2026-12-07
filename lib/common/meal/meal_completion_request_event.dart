import '../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../features/meal_advisor/domain/models/meal_activity_dose_suggestion.dart';
import '../../features/meal_advisor/domain/models/meal_advisor_config.dart';
import '../../features/meal_advisor/domain/services/meal_advisor.dart';
import '../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'meal_add_on_bolus_context.dart';

/// The calculator instruction for a meal's open add-on or completion request.
///
/// The meal monitor and every screen that reopens AAPS for the same request
/// build it here: the calculator controller keeps evidence only for an
/// identical request, so a differing schedule would replace the monitor's.
AapsBolusSuggestionNotificationEvent? mealCompletionRequestEvent({
  required int mealId,
  String? mealName,
  required MealAddOnBolusContext request,
  required ExtendedCarbsScheduleSettings configuredSchedule,
  MealActivityDoseSuggestion? activityDoseSuggestion,
}) {
  final pendingExtendedCarbs = request.extendedCarbsConfirmed
      ? 0
      : request.requestedExtendedCarbs;
  if (request.requestedCarbs == 0 && pendingExtendedCarbs == 0) return null;
  final schedule = pendingExtendedCarbs > 0
      ? MealAdvisor(
          config: MealAdvisorConfig(
            extendedCarbsScheduleSettings: configuredSchedule,
          ),
        ).getPostMealExtendedCarbsScheduleSettings()
      : const ExtendedCarbsScheduleSettings.defaults();
  return AapsBolusSuggestionNotificationEvent(
    mealId: mealId,
    mealName: mealName,
    activityDoseSuggestion: request.requestedCarbs > 0
        ? activityDoseSuggestion
        : null,
    carbs: request.requestedCarbs,
    extendedCarbs: pendingExtendedCarbs,
    extendedCarbsAreAdditional: true,
    openMealRequestAt: request.requestedAt,
    extendedCarbsDeliveryMode: schedule.deliveryMode,
    extendedCarbsDelayMinutes: schedule.delayMinutes,
    extendedCarbsDurationMinutes: schedule.durationMinutes,
  );
}
