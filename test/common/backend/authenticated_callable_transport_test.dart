import 'dart:convert';

import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('local demo project cannot send cloud callable requests', () async {
    final transport = AuthenticatedCallableTransport(
      client: MockClient(
        (_) async => throw StateError('Unexpected network request'),
      ),
      projectId: 'demo-diabeatthis-family',
      identity: () async => throw StateError('Unexpected token retrieval'),
      currentUid: () => 'local-user',
    );
    await expectLater(
      transport.call('createFamilyInviteV2', {}),
      throwsA(
        isA<CallableFailure>().having(
          (error) => error.code,
          'code',
          'unavailable',
        ),
      ),
    );
  });

  for (final status in [403, 503]) {
    test(
      'pairing drops private details and normalizes client errors: $status',
      () async {
        final transport = AuthenticatedCallableTransport(
          client: MockClient(
            (_) async => http.Response(
              '{"error":{"status":"PERMISSION_DENIED","details":{"reason":"private-server-detail"}}}',
              status,
            ),
          ),
          projectId: 'test',
          identity: () async =>
              const CallableIdentity('child', 'token', 'attestation'),
          currentUid: () => 'child',
        );
        await expectLater(
          transport.call('requestFamilyJoinV2', {}),
          throwsA(
            isA<CallableFailure>()
                .having((error) => error.code, 'code', 'unavailable')
                .having((error) => error.rejectionReason, 'reason', isNull)
                .having(
                  (error) => error.rejectionCode,
                  'rejection code',
                  status == 403 ? 'permission-denied' : null,
                ),
          ),
        );
      },
    );
  }
  test(
    'calls include Google ID token and App Check without accepting arbitrary function names',
    () async {
      var calls = 0;
      final transport = AuthenticatedCallableTransport(
        client: MockClient((request) async {
          calls++;
          expect(request.headers['Authorization'], 'Bearer google-token');
          expect(request.headers['X-Firebase-AppCheck'], 'attestation');
          expect(jsonDecode(request.body), {'data': <String, dynamic>{}});
          return http.Response('{"result":{"members":[],"pending":null}}', 200);
        }),
        projectId: 'test-project',
        identity: () async =>
            const CallableIdentity('parent', 'google-token', 'attestation'),
        currentUid: () => 'parent',
      );
      await transport.call('createFamilyInviteV2', {});
      await expectLater(
        transport.call('sendNotificationToUser', {'uid': 'victim'}),
        throwsA(isA<CallableFailure>()),
      );
      await expectLater(
        transport.call('getFamilyStatus', {}),
        throwsA(isA<CallableFailure>()),
      );
      expect(calls, 1);
    },
  );
  test('responses from previous Google account are discarded', () async {
    var uid = 'old-parent';
    final transport = AuthenticatedCallableTransport(
      client: MockClient((_) async {
        uid = 'new-parent';
        return http.Response(
          '{"result":{"members":[{"id":"old-child"}]}}',
          200,
        );
      }),
      projectId: 'test',
      identity: () async =>
          const CallableIdentity('old-parent', 'token', 'app-token'),
      currentUid: () => uid,
    );
    await expectLater(
      transport.call('createFamilyInviteV2', {}),
      throwsA(isA<CallableFailure>()),
    );
  });
  test(
    'retired operations are rejected and pairing uses the configured HTTPS project',
    () async {
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.url.scheme, 'https');
        expect(
          request.url.host,
          'europe-west1-test-project.cloudfunctions.net',
        );
        expect(request.headers['Authorization'], 'Bearer google-token');
        expect(request.headers['X-Firebase-AppCheck'], 'attestation');
        paths.add(request.url.path);
        return http.Response('{"result":{}}', 200);
      });
      addTearDown(client.close);
      final transport = AuthenticatedCallableTransport(
        client: client,
        projectId: 'test-project',
        identity: () async =>
            const CallableIdentity('parent', 'google-token', 'attestation'),
        currentUid: () => 'parent',
      );
      for (final function in [
        'registerFamilyChatNotifications',
        'registerMealDecisionNotifications',
        'clearFamilyChatHistory',
        'sendFamilyChatMessage',
        'claimFamilyChatTreatment',
        'fetchFamilyChatMessageStates',
        'mealDecision',
      ]) {
        await expectLater(
          transport.call(function, {}),
          throwsA(
            isA<CallableFailure>().having(
              (error) => error.code,
              'code',
              'invalid-argument',
            ),
          ),
        );
      }
      await transport.call('createFamilyInviteV2', {});
      expect(paths, ['/createFamilyInviteV2']);
    },
  );
  test('missing App Check blocks the request before network access', () async {
    final transport = AuthenticatedCallableTransport(
      client: MockClient((_) async => throw StateError('Must not call')),
      projectId: 'test',
      identity: () async => const CallableIdentity('parent', 'token', ''),
      currentUid: () => 'parent',
    );
    await expectLater(
      transport.call('createFamilyInviteV2', {}),
      throwsA(isA<CallableFailure>()),
    );
  });
}
