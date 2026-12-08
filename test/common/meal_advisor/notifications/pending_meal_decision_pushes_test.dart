import 'package:diabeatthis/common/family_sync/active_child_device_guard.dart';
import 'package:diabeatthis/common/meal_advisor/notifications/pending_meal_decision_pushes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const admitted = FamilyDeviceAdmissionState.admitted;
  const denied = FamilyDeviceAdmissionState.denied;
  const unavailable = FamilyDeviceAdmissionState.unavailable;
  late PendingMealDecisionPushes store;
  late DateTime now;
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    now = DateTime(2026, 1, 1);
    store = PendingMealDecisionPushes(clock: () => now);
  });

  test(
    'deferral is locally originated, account-bound, bounded and non-renewing',
    () async {
      await store.defer('one', 'foreign-id');
      expect(await store.pending('one'), isEmpty);
      await store.recordOrigin('one', 'local-id');
      await store.defer('two', 'local-id');
      expect(await store.pending('two'), isEmpty);
      await store.defer('one', 'local-id');
      now = now.add(const Duration(minutes: 1));
      await store.defer('one', 'local-id');
      expect(await store.pending('one'), ['local-id']);
      now = now.add(const Duration(minutes: 1));
      expect(await store.pending('one'), isEmpty);
      for (var i = 0; i < 30; i++) {
        await store.recordOrigin('one', 'local-$i');
        await store.defer('one', 'local-$i');
        now = now.add(const Duration(milliseconds: 1));
      }
      expect(await store.pending('one'), hasLength(16));
      await store.retainAccount('two');
      expect(await store.pending('one'), isEmpty);
    },
  );

  test(
    'retry needs fresh admission and request scope; uncertainty never presents',
    () async {
      await store.recordOrigin('one', 'local-id');
      await store.defer('one', 'local-id');
      var status = unavailable;
      var requestStatus = admitted;
      var shown = 0, verified = 0, checks = 0;
      var active = true;
      Future<bool> retry() => store.retry(
        uid: 'one',
        id: 'local-id',
        isCurrent: () => active,
        eligible: () async => true,
        check: () async {
          checks++;
          return status;
        },
        verifyRequest: () async {
          verified++;
          return requestStatus;
        },
        present: () async {
          shown++;
        },
      );
      expect(await retry(), isTrue);
      expect(shown, 0);
      expect(verified, 0);
      expect(await store.pending('one'), ['local-id']);
      status = admitted;
      requestStatus = unavailable;
      expect(await retry(), isTrue);
      expect(shown, 0);
      requestStatus = denied;
      expect(await retry(), isFalse);
      expect(shown, 0);
      expect(await store.pending('one'), isEmpty);
      await store.defer('one', 'local-id');
      requestStatus = admitted;
      checks = 0;
      expect(await retry(), isFalse);
      expect(checks, 2);
      expect(shown, 1);
      expect(await store.pending('one'), isEmpty);
      expect(await retry(), isFalse);
      expect(shown, 1);
    },
  );

  test(
    'account change or supersession during verification never presents',
    () async {
      await store.recordOrigin('one', 'local-id');
      await store.defer('one', 'local-id');
      var active = true;
      var shown = 0;
      expect(
        await store.retry(
          uid: 'one',
          id: 'local-id',
          isCurrent: () => active,
          eligible: () async => true,
          check: () async => admitted,
          verifyRequest: () async {
            active = false;
            return admitted;
          },
          present: () async {
            shown++;
          },
        ),
        isFalse,
      );
      expect(shown, 0);
      active = true;
      var checks = 0;
      expect(
        await store.retry(
          uid: 'one',
          id: 'local-id',
          isCurrent: () => active,
          eligible: () async => true,
          check: () async => ++checks == 1 ? admitted : denied,
          verifyRequest: () async => admitted,
          present: () async {
            shown++;
          },
        ),
        isFalse,
      );
      expect(shown, 0);
      expect(await store.pending('one'), isEmpty);
    },
  );
}
