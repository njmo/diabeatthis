import 'dart:async';

import 'package:diabeatthis/core/notifications/family_push_token_retirement.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  test(
    'failed retirement persists and both channels wait for one retry',
    () async {
      final previousPlatform = SharedPreferencesAsyncPlatform.instance;
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(
        () => SharedPreferencesAsyncPlatform.instance = previousPlatform,
      );

      await expectLater(
        FamilyPushTokenRetirement.request(
          () async => throw StateError('offline'),
        ),
        throwsStateError,
      );

      final started = Completer<void>();
      final resumed = Completer<void>();
      var calls = 0;
      Future<void> deleteToken() async {
        calls++;
        started.complete();
        await resumed.future;
      }

      final chat = FamilyPushTokenRetirement.retry(deleteToken);
      final decision = FamilyPushTokenRetirement.retry(deleteToken);
      await started.future;
      expect(calls, 1);
      resumed.complete();
      await Future.wait([chat, decision]);
      await FamilyPushTokenRetirement.retry(deleteToken);
      expect(calls, 1);
    },
  );

  test('an explicit retirement is not cleared by an earlier request', () async {
    final previousPlatform = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    addTearDown(
      () => SharedPreferencesAsyncPlatform.instance = previousPlatform,
    );

    final started = Completer<void>();
    final resume = Completer<void>();
    final first = FamilyPushTokenRetirement.request(() async {
      started.complete();
      await resume.future;
    });
    await started.future;
    final second = FamilyPushTokenRetirement.request(
      () async => throw StateError('offline'),
    );
    final secondFailed = expectLater(second, throwsStateError);
    resume.complete();
    await first;
    await secondFailed;

    var retried = false;
    await FamilyPushTokenRetirement.retry(() async => retried = true);
    expect(retried, isTrue);
  });
}
