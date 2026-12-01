import 'family_request.dart';

typedef FamilyRequestChatDelivery = ({
  int accountOffGeneration,
  int familyOffGeneration,
});

/// Firestore has already recorded a terminal outcome for this request.
final class TreatmentRequestClosed implements Exception {
  const TreatmentRequestClosed();
}

abstract interface class FamilyRequestDatabase {
  Stream<FamilyRequest?> watch(FamilyRequestAddress address);

  Future<FamilyRequest?> read(FamilyRequestAddress address);

  Future<
    ({TreatmentRequestDetails details, DateTime startedAt, DateTime expiresAt})
  >
  reserveTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
    required FamilyRequestChatDelivery authorization,
  });

  Future<void> finishTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
  });

  Future<void> closeTreatmentWithoutConsumption(FamilyRequestAddress address);

  Future<void> answerDecision(
    FamilyRequestAddress address,
    MealDecisionRequestResult answer,
  );

  Future<void> rejectDecision(FamilyRequestAddress address);

  Future<DateTime> reserveDecisionAcceptance(
    FamilyRequestAddress address, {
    required String operationId,
  });

  Future<void> finishDecisionAcceptance(
    FamilyRequestAddress address, {
    required String operationId,
  });

  Future<void> create({
    required FamilyRequestAddress address,
    required FamilyRequestParticipant sender,
    required FamilyRequestParticipant recipient,
    required DateTime expiresAt,
    required FamilyRequestDetails details,
    required FamilyRequestChatDelivery delivery,
  });
}
