import '../../../common/meal_advisor/meal_decision_answer.dart';

enum FamilyRequestStatus {
  pending,
  processing,
  confirmed,
  rejected,
  answered,
  accepted,
  expired,
}

typedef FamilyRequestParticipant = ({String uid, String epoch});
typedef FamilyRequestAddress = ({String familyId, String requestId});

sealed class FamilyRequestDetails {
  const FamilyRequestDetails();
}

final class TreatmentRequestDetails extends FamilyRequestDetails {
  const TreatmentRequestDetails({
    required this.foodName,
    required this.quantity,
    required this.unit,
    required this.carbohydrates,
    this.ingredientMirrorId,
    this.gramsPerUnit,
    this.carbsPerUnit,
  });

  final String foodName;
  final double quantity;
  final String unit;
  final double carbohydrates;
  final String? ingredientMirrorId;
  final double? gramsPerUnit;
  final double? carbsPerUnit;
}

final class MealDecisionRequestDetails extends FamilyRequestDetails {
  const MealDecisionRequestDetails({
    required this.mealMirrorId,
    required this.mealName,
    required this.mealId,
    required this.sourceId,
    this.mealChangeToken,
    this.mirrorConsentRevision,
    this.timeoutFallback = 'app',
    this.allowManualDecision = true,
    this.advisorSuggestion,
  });

  final String mealMirrorId;
  final String mealName;
  final int mealId;
  final String sourceId;
  final String? mealChangeToken;
  final int? mirrorConsentRevision;
  final String timeoutFallback;
  final bool allowManualDecision;
  final Map<String, Object?>? advisorSuggestion;
}

sealed class FamilyRequestResult {
  const FamilyRequestResult();
}

final class TreatmentRequestResult extends FamilyRequestResult {
  const TreatmentRequestResult({required this.quantity});
  final double quantity;
}

final class MealDecisionRequestResult extends FamilyRequestResult {
  const MealDecisionRequestResult({
    required this.answer,
    required this.message,
    this.minutes,
  });

  final MealDecisionAnswer answer;
  final String message;
  final int? minutes;
}

final class FamilyRequest {
  const FamilyRequest({
    required this.address,
    required this.sender,
    required this.recipient,
    required this.createdAt,
    required this.expiresAt,
    required this.status,
    required this.details,
    this.result,
    this.resolvedAt,
    this.processingAt,
    this.eligibleCaregiverKeys = const [],
    this.claimedByUid,
    this.handoverFromUid,
    this.decisionPresence,
  });

  final FamilyRequestAddress address;
  final FamilyRequestParticipant sender;
  final FamilyRequestParticipant recipient;
  final DateTime createdAt;
  final DateTime expiresAt;
  final FamilyRequestStatus status;
  final FamilyRequestDetails details;
  final FamilyRequestResult? result;
  final DateTime? resolvedAt;
  final DateTime? processingAt;
  final List<String> eligibleCaregiverKeys;
  final String? claimedByUid;
  final String? handoverFromUid;
  final ({String uid, String stage, bool present, DateTime updatedAt})?
  decisionPresence;

  FamilyRequestStatus statusAt(DateTime now) =>
      (status == FamilyRequestStatus.pending ||
              status == FamilyRequestStatus.answered) &&
          !now.isBefore(expiresAt)
      ? FamilyRequestStatus.expired
      : status;
}
