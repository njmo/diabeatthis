import '../../../../common/l10n/language.dart';
import '../../../../features/dashboard/data/utils/meal_advisor.dart';
import '../../../../features/meal_advisor/domain/models/meal_activity_dose_suggestion.dart';
import '../../../../features/meal_advisor/domain/utils/extended_carbs_schedule_formatter.dart';
import '../../../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import '../models/notification_event.dart';
import '../models/notification_event_type.dart';
import '../models/notification_key.dart';

class MealSuggestionNotificationEvent implements NotificationEvent {
  MealSuggestionNotificationEvent({
    required this.mealId,
    required this.minutes,
    required this.decision,
    required this.carbs,
    this.activityDoseSuggestion,
    this.extendedCarbs = 0,
    this.extendedCarbsAreAdditional = false,
    this.openMealRequestAt,
    this.extendedCarbsDeliveryMode = ExtendedCarbsDeliveryMode.extendedCarbs,
    this.extendedCarbsDelayMinutes = 45,
    this.extendedCarbsDurationMinutes = 120,
    this.isAddOn = false,
    this.isPlannedAdvice = false,
  });

  final int mealId;
  final MealDecision decision;
  final int minutes;
  final MealActivityDoseSuggestion? activityDoseSuggestion;
  final int carbs;
  final int extendedCarbs;
  final bool extendedCarbsAreAdditional;

  /// The `requestedAt` of the meal's open add-on or completion request this
  /// instruction describes; once that request ends or is replaced, the
  /// instruction must not be registered.
  final DateTime? openMealRequestAt;
  final ExtendedCarbsDeliveryMode extendedCarbsDeliveryMode;
  final int extendedCarbsDelayMinutes;
  final int extendedCarbsDurationMinutes;
  final bool isAddOn;
  final bool isPlannedAdvice;

  @override
  NotificationEventType get type => isPlannedAdvice
      ? NotificationEventType.plannedMealAdvice
      : NotificationEventType.mealSuggestion;

  @override
  String get notificationResponseEvent => 'meal_suggestion_response';

  @override
  NotificationKey get key => NotificationKey(type: type, entityId: mealId);

  @override
  String get title => isAddOn
      ? lang.notificationMealSuggestionAddOnTitle
      : lang.notificationMealSuggestionTitle;

  @override
  String get body {
    if (extendedCarbsAreAdditional && extendedCarbs > 0) {
      return lang.notificationMealSuggestionBolus(
        carbs,
        lang.notificationAdditionalExtendedCarbsSchedule(
          extendedCarbs,
          formatExtendedCarbsScheduleMinutes(extendedCarbsDelayMinutes),
          formatExtendedCarbsScheduleMinutes(extendedCarbsDurationMinutes),
        ),
      );
    }
    if (isAddOn) {
      if (carbs > 0) {
        return lang.notificationMealSuggestionAddOnWithCarbs(carbs);
      }
      return lang.notificationMealSuggestionAddOnWithoutCarbs;
    }

    final extendedCarbsText = extendedCarbs > 0
        ? formatExtendedCarbsInstruction(
            extendedCarbs,
            settings: ExtendedCarbsScheduleSettings(
              deliveryMode: extendedCarbsDeliveryMode,
              delayMinutes: extendedCarbsDelayMinutes,
              durationMinutes: extendedCarbsDurationMinutes,
            ),
          )
        : '';

    switch (decision) {
      case MealDecision.eatNowBolusLater:
        return lang.notificationMealSuggestionEatNowBolusLater(
          extendedCarbsText,
        );
      case MealDecision.bolusAndEatNow:
        return lang.notificationMealSuggestionBolusAndEatNow(
          carbs,
          extendedCarbsText,
        );
      case MealDecision.bolusWaitThenEat:
        return lang.notificationMealSuggestionBolusWaitThenEat(
          carbs,
          minutes,
          extendedCarbsText,
        );
      case MealDecision.bolus:
        return lang.notificationMealSuggestionBolus(carbs, extendedCarbsText);
    }
  }

  @override
  Map<String, Object?> toPayload() => {
    'response_event_type': notificationResponseEvent,
    'action_data': {'mealId': mealId},
  };

  @override
  Map<String, Object?> toJson() => {
    'mealId': mealId,
    'minutes': minutes,
    'carbs': carbs,
    if (activityDoseSuggestion != null)
      'activityDoseSuggestion': activityDoseSuggestion!.toJson(),
    'extendedCarbs': extendedCarbs,
    if (extendedCarbsAreAdditional) 'extendedCarbsAreAdditional': true,
    if (openMealRequestAt != null)
      'openMealRequestAt': openMealRequestAt!.millisecondsSinceEpoch,
    'extendedCarbsDeliveryMode': extendedCarbsDeliveryMode.name,
    'extendedCarbsDelayMinutes': extendedCarbsDelayMinutes,
    'extendedCarbsDurationMinutes': extendedCarbsDurationMinutes,
    'decision': decision.index,
    'isAddOn': isAddOn,
    if (isPlannedAdvice) 'isPlannedAdvice': true,
  };

  factory MealSuggestionNotificationEvent.fromPayload(
    Map<String, dynamic> json,
  ) {
    return MealSuggestionNotificationEvent(
      mealId: json['mealId'] as int,
      minutes: json['minutes'] as int,
      carbs: json['carbs'] as int,
      activityDoseSuggestion: MealActivityDoseSuggestion.fromJson(
        json['activityDoseSuggestion'],
      ),
      extendedCarbs: json['extendedCarbs'] as int? ?? 0,
      extendedCarbsAreAdditional:
          json['extendedCarbsAreAdditional'] as bool? ?? false,
      openMealRequestAt: switch (json['openMealRequestAt']) {
        final int at => DateTime.fromMillisecondsSinceEpoch(at),
        _ => null,
      },
      extendedCarbsDeliveryMode: _deliveryModeFromJson(
        json['extendedCarbsDeliveryMode'] as String?,
      ),
      extendedCarbsDelayMinutes:
          json['extendedCarbsDelayMinutes'] as int? ?? 45,
      extendedCarbsDurationMinutes:
          json['extendedCarbsDurationMinutes'] as int? ?? 120,
      decision: MealDecision.values[json['decision'] as int],
      isAddOn: json['isAddOn'] as bool? ?? false,
      isPlannedAdvice: json['isPlannedAdvice'] == true,
    );
  }
}

ExtendedCarbsDeliveryMode _deliveryModeFromJson(String? value) {
  return ExtendedCarbsDeliveryMode.values.firstWhere(
    (mode) => mode.name == value,
    orElse: () => ExtendedCarbsDeliveryMode.extendedCarbs,
  );
}
