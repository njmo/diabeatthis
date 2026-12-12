import 'package:diabeatthis/common/family_sync/firestore_family_quick_treatment.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_answer.dart';
import 'package:diabeatthis/features/family_request/data/firestore_family_request_database.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/firestore_family_chat_test_adapter.dart';

void main() {
  test(
    'a revoked caregiver cannot answer or decline a meal decision',
    () async {
      const request = 'families/family/requests/decision';
      const address = (familyId: 'family', requestId: 'decision');
      final firestore = FamilyChatTestFirestoreStore()
        ..documents[request] = {'type': 'mealDecision', 'status': 'pending'};
      var checks = 0;
      final requests = FirestoreFamilyRequestDatabase(
        firestore,
        currentUid: () => 'caregiver',
        hasFamilyConsent: (uid) async {
          expect(uid, 'caregiver');
          return ++checks == 1;
        },
      );
      await expectLater(
        requests.answerDecision(
          address,
          MealDecisionRequestResult(
            answer: MealDecisionAnswer.values.first,
            message: 'Test decision',
            minutes: 5,
          ),
        ),
        throwsStateError,
      );
      await expectLater(requests.rejectDecision(address), throwsStateError);
      expect(checks, 3);
      expect(firestore.documents[request]?['status'], 'pending');
      expect(firestore.transactionWrites, isEmpty);
    },
  );

  test(
    'a withdrawal during request creation prevents the family write',
    () async {
      final firestore = FamilyChatTestFirestoreStore()
        ..documents.addAll({
          'families/family': {
            'memberUids': ['child', 'caregiver'],
          },
          'families/family/members/caregiver': {'displayName': 'Caregiver'},
        });
      final requests = FirestoreFamilyRequestDatabase(firestore);
      var checks = 0;
      await expectLater(
        requests.create(
          address: (familyId: 'family', requestId: 'request'),
          sender: (uid: 'caregiver', epoch: 'c1'),
          recipient: (uid: 'child', epoch: 'c2'),
          expiresAt: DateTime(2026, 12, 12, 12),
          details: const TreatmentRequestDetails(
            foodName: 'Juice',
            quantity: 1,
            unit: 'portion',
            carbohydrates: 10,
          ),
          delivery: (accountOffGeneration: 0, familyOffGeneration: 0),
          permitted: () async => ++checks == 1,
        ),
        throwsStateError,
      );
      expect(checks, 2);
      expect(firestore.transactionWrites, isEmpty);
      expect(
        firestore.documents.containsKey('families/family/requests/request'),
        isFalse,
      );
    },
  );

  test(
    'a withdrawal during quick treatment edits prevents the family write',
    () async {
      final firestore = FamilyChatTestFirestoreStore();
      final settings = FirestoreFamilyQuickTreatment(firestore, 'family');
      var checks = 0;
      await expectLater(
        settings.save(
          source: 'source',
          expectedRevision: 0,
          items: const [
            {'name': 'Juice'},
          ],
          isCurrent: () => true,
          hasConsent: () async => ++checks == 1,
        ),
        throwsStateError,
      );
      expect(checks, 2);
      expect(firestore.transactionWrites, isEmpty);
    },
  );
}
