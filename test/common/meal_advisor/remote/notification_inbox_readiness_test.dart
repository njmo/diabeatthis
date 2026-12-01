import 'dart:async';

import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/meal_advisor/remote/firestore_meal_decision_inbox.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Controller extends MealDecisionRemoteController {
  @override
  MealDecisionRemoteInbox build() => const MealDecisionRemoteInbox();
}

class _Reader implements MealDecisionInboxReader {
  _Reader(this.fetch);
  final Future<Map<String, dynamic>> Function() fetch;

  @override
  Future<Map<String, dynamic>> read(String uid) => fetch();
}

void main() {
  test(
    'malformed server response is not an authoritative empty inbox',
    () async {
      final container = ProviderContainer(
        overrides: [
          googleAccountProvider.overrideWith(
            (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
          ),
          mealDecisionInboxReaderProvider.overrideWithValue(_Reader(() async => <String, dynamic>{})),
          mealDecisionRemoteControllerProvider.overrideWith(_Controller.new),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(googleAccountProvider, (_, _) {});
      addTearDown(subscription.close);
      await container.read(googleAccountProvider.future);
      await container
          .read(mealDecisionRemoteControllerProvider.notifier)
          .refresh();
      final inbox = container.read(mealDecisionRemoteControllerProvider);
      expect(inbox.failed, isTrue);
      expect(inbox.canResolveNotificationFor('parent'), isFalse);
    },
  );

  test(
    'cold-start inbox cannot resolve a tap before a successful current-account fetch',
    () async {
      final response = Completer<Map<String, dynamic>>();
      final container = ProviderContainer(
        overrides: [
          googleAccountProvider.overrideWith(
            (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
          ),
          mealDecisionInboxReaderProvider.overrideWithValue(_Reader(() => response.future)),
          mealDecisionRemoteControllerProvider.overrideWith(_Controller.new),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(googleAccountProvider, (_, _) {});
      addTearDown(subscription.close);
      expect(
        const MealDecisionRemoteInbox().canResolveNotificationFor(null),
        isFalse,
      );
      await container.read(googleAccountProvider.future);
      final controller = container.read(
        mealDecisionRemoteControllerProvider.notifier,
      );
      expect(
        container
            .read(mealDecisionRemoteControllerProvider)
            .canResolveNotificationFor('parent'),
        isFalse,
      );
      final pending = controller.refresh();
      expect(
        container
            .read(mealDecisionRemoteControllerProvider)
            .canResolveNotificationFor('parent'),
        isFalse,
      );
      response.complete({'requests': <Object>[]});
      await pending;
      final inbox = container.read(mealDecisionRemoteControllerProvider);
      expect(inbox.canResolveNotificationFor('parent'), isTrue);
      expect(inbox.canResolveNotificationFor('other-account'), isFalse);
      expect(inbox.canResolveNotificationFor(null), isFalse);
      expect(inbox.byId('missing'), isNull);
    },
  );

  test('failed or loading reads cannot discard an intent', () {
    expect(
      const MealDecisionRemoteInbox(
        accountUid: 'parent',
        failed: true,
      ).canResolveNotificationFor('parent'),
      isFalse,
    );
    expect(
      const MealDecisionRemoteInbox(
        accountUid: 'parent',
        loading: true,
        authoritative: true,
      ).canResolveNotificationFor('parent'),
      isFalse,
    );
    expect(
      const MealDecisionRemoteInbox(
        accountUid: 'parent',
      ).canResolveNotificationFor('parent'),
      isFalse,
    );
  });
}
