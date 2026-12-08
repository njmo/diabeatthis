import '../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import '../../handoff/handoff_progress.dart';
import 'meal_calculator_evidence.dart';
import 'meal_handoff_instruction.dart';

class MealCalculatorRequest {
  MealCalculatorRequest({
    required this.event,
    required this.openedAt,
    this.sessionId,
    this.contextRequestedAt,
    Map<String, dynamic>? evidence,
  }) : tracker = MealCalculatorEvidence(event: event, openedAt: openedAt) {
    if (evidence != null) tracker.update(evidence);
  }

  final AapsBolusSuggestionNotificationEvent event;
  final DateTime openedAt;
  final DateTime? contextRequestedAt;
  String? sessionId;
  final MealCalculatorEvidence tracker;
  bool instructionNotificationCleared = false;
  bool extendedCarbsReminderShown = false;
  bool acceptedByMeal = false;
  List<int> acceptedWizardTimes = [];

  /// Grams AAPS shows for this request after the monitor's last check, with
  /// entries owned elsewhere or left unlinked already excluded. Rebuilding the
  /// tracker from [toJson] cannot repeat those exclusions, so the card reads
  /// this instead; null until the monitor has checked the request.
  ({int carbs, int extendedCarbs, bool carbsOwnershipKnown})? shownInAaps;

  bool get hasPendingScheduledExtendedCarbs =>
      event.extendedCarbs > 0 &&
      event.extendedCarbsDeliveryMode != ExtendedCarbsDeliveryMode.extraBolus &&
      event.extendedCarbsDelayMinutes != null &&
      event.extendedCarbsDurationMinutes != null &&
      !tracker.extendedCarbsConfirmed;

  bool matchesMealStage(int mealId, DateTime? addOnRequestedAt) =>
      event.mealId == mealId && contextRequestedAt == addOnRequestedAt;

  HandoffProgress get progress => HandoffProgress({
    // The PiP row acknowledges the calculator entry as soon as it matches.
    MealHandoffInstruction.bolusAction:
        tracker.carbsEntered || tracker.bolusConfirmed,
    if (event.extendedCarbs > 0)
      MealHandoffInstruction.extendedCarbsAction:
          tracker.extendedCarbsConfirmed,
  });

  List<bool> get completedRows => progress.completedRows([
    MealHandoffInstruction.bolusAction,
    if (event.hasActivityDoseSuggestion) MealHandoffInstruction.bolusAction,
    if (event.extendedCarbs > 0) MealHandoffInstruction.extendedCarbsAction,
    if (!event.hasActivityDoseSuggestion &&
        event.extendedCarbs > 0 &&
        event.extendedCarbsDelayMinutes != null &&
        event.extendedCarbsDurationMinutes != null)
      MealHandoffInstruction.extendedCarbsAction,
  ]);

  Map<String, dynamic> toJson() => {
    'event': event.toJson(),
    'openedAt': openedAt.millisecondsSinceEpoch,
    'sessionId': sessionId,
    'contextRequestedAt': contextRequestedAt?.millisecondsSinceEpoch,
    'evidence': tracker.evidence,
    'instructionNotificationCleared': instructionNotificationCleared,
    'extendedCarbsReminderShown': extendedCarbsReminderShown,
    'acceptedByMeal': acceptedByMeal,
    'acceptedWizardTimes': acceptedWizardTimes,
    if (shownInAaps case final shown?)
      'shownInAaps': {
        'carbs': shown.carbs,
        'extendedCarbs': shown.extendedCarbs,
        'carbsOwnershipKnown': shown.carbsOwnershipKnown,
      },
  };

  factory MealCalculatorRequest.fromJson(Map<String, dynamic> json) {
    final request = MealCalculatorRequest(
      event: AapsBolusSuggestionNotificationEvent.fromPayload(
        Map<String, dynamic>.from(json['event'] as Map),
      ),
      openedAt: DateTime.fromMillisecondsSinceEpoch(json['openedAt'] as int),
      sessionId: json['sessionId'] as String?,
      contextRequestedAt: json['contextRequestedAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              json['contextRequestedAt'] as int,
            ),
      evidence: Map<String, dynamic>.from(json['evidence'] as Map),
    );
    request.instructionNotificationCleared =
        json['instructionNotificationCleared'] as bool? ?? false;
    request.extendedCarbsReminderShown =
        json['extendedCarbsReminderShown'] as bool? ?? false;
    request.acceptedByMeal = json['acceptedByMeal'] as bool? ?? false;
    request.acceptedWizardTimes =
        (json['acceptedWizardTimes'] as List?)?.cast<int>() ?? [];
    if (json['shownInAaps'] case final Map shown) {
      request.shownInAaps = (
        carbs: shown['carbs'] as int? ?? 0,
        extendedCarbs: shown['extendedCarbs'] as int? ?? 0,
        carbsOwnershipKnown: shown['carbsOwnershipKnown'] as bool? ?? false,
      );
    }
    return request;
  }
}
