import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/submit_family_plan_use_case.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'definitive SDK refusal releases the draft and transient failure retains it',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      var transient = false;
      final store = FamilyPlanSubmissionStore(db);
      final submission = SubmitFamilyPlanUseCase(
        store,
        (uid) => uid == 'parent',
        sendSdk: (uid, plan) async {
          expect(await store.pending(uid), plan);
          throw CallableFailure(
            transient ? 'unavailable' : 'failed-precondition',
          );
        },
      );
      final draft = {'id': 'a' * 32, 'sourceId': 'b' * 32};
      await store.reserve('parent', draft);
      await expectLater(
        submission.sendReserved('parent', draft),
        throwsA(isA<CallableFailure>()),
      );
      expect(await store.pending('parent'), isNull);
      transient = true;
      await store.reserve('parent', draft);
      await expectLater(
        submission.sendReserved('parent', draft),
        throwsA(isA<CallableFailure>()),
      );
      expect(await store.pending('parent'), draft);
    },
  );
}
