import 'dart:async';

import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/meal_advisor/remote/firestore_meal_decision_inbox.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class RefreshTestController extends MealDecisionRemoteController {
  @override
  MealDecisionRemoteInbox build() => const MealDecisionRemoteInbox();
}

class _InboxReader implements MealDecisionInboxReader {
  _InboxReader(this.fetch);

  final Future<Map<String, dynamic>> Function() fetch;

  @override
  Future<Map<String, dynamic>> read(String uid) => fetch();
}

void main() {
  test('concurrent refresh callers wait through the coalesced fetch', () async {
    final first = Completer<Map<String, dynamic>>();
    final second = Completer<Map<String, dynamic>>();
    final beganFirst = Completer<void>();
    final beganSecond = Completer<void>();
    var count = 0;
    final reader = _InboxReader(() {
      if (++count == 1) {
        beganFirst.complete();
        return first.future;
      }
      beganSecond.complete();
      return second.future;
    });
    final container = ProviderContainer(
      overrides: [
        googleAccountProvider.overrideWith(
          (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
        ),
        mealDecisionInboxReaderProvider.overrideWithValue(reader),
        mealDecisionRemoteControllerProvider.overrideWith(
          RefreshTestController.new,
        ),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(googleAccountProvider, (_, _) {});
    addTearDown(subscription.close);
    await container.read(googleAccountProvider.future);
    final controller = container.read(
      mealDecisionRemoteControllerProvider.notifier,
    );
    var completed = false;
    final a = controller.refresh().then((_) => completed = true);
    await beganFirst.future;
    final b = controller.refresh();
    first.complete({'requests': <Object>[]});
    await beganSecond.future;
    expect(completed, isFalse);
    second.complete({'requests': <Object>[]});
    await Future.wait([a, b]);
    expect(count, 2);
    expect(completed, isTrue);
    expect(
      container.read(mealDecisionRemoteControllerProvider).failed,
      isFalse,
    );
  });
}
