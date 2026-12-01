import 'dart:async';

import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/family/firebase_family_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'family status observes Firestore changes only while the app has listeners',
    () {
      fakeAsync((time) {
        var calls = 0;
        var subscriptions = 0;
        final changes = StreamController<void>.broadcast(
          onListen: () => subscriptions++,
        );
        Future<Map<String, dynamic>> readStatus() async {
          calls++;
          return {'members': <Object>[], 'pending': null};
        }

        final repository = FirebaseFamilyRepository(
          AuthenticatedCallableTransport(
            client: MockClient(
              (_) async => throw StateError('Unexpected callable'),
            ),
            projectId: 'test',
            currentUid: () => 'parent',
            identity: () async =>
                const CallableIdentity('parent', 'token', 'app-token'),
          ),
          readStatus: readStatus,
          readObservedStatus: (observe) {
            observe('users/parent/family/current');
            return readStatus();
          },
          watchDocument: (path) {
            expect(path, 'users/parent/family/current');
            return changes.stream;
          },
        );
        final first = repository.watchStatus().listen((_) {});
        final second = repository.watchStatus().listen((_) {});
        time.flushMicrotasks();
        expect(calls, 1);
        expect(subscriptions, 1);
        time.elapse(const Duration(seconds: 12));
        expect(calls, 1);
        changes.add(null);
        time.flushMicrotasks();
        expect(calls, 2);
        var lateSubscriberUpdates = 0;
        final lateSubscriber = repository.watchStatus().listen(
          (_) => lateSubscriberUpdates++,
        );
        time.flushMicrotasks();
        expect(lateSubscriberUpdates, 1);
        unawaited(lateSubscriber.cancel());
        repository.didChangeAppLifecycleState(AppLifecycleState.paused);
        time.elapse(const Duration(seconds: 6));
        changes.add(null);
        time.flushMicrotasks();
        expect(calls, 2);
        repository.didChangeAppLifecycleState(AppLifecycleState.resumed);
        time.flushMicrotasks();
        expect(calls, 3);
        expect(subscriptions, 2);
        unawaited(first.cancel());
        unawaited(second.cancel());
        time.flushMicrotasks();
        time.elapse(const Duration(seconds: 6));
        expect(calls, 3);
        repository.dispose();
        unawaited(changes.close());
        time.flushMicrotasks();
        expect(time.nonPeriodicTimerCount, 0);
      });
    },
  );
}
