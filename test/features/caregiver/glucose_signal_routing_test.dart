import 'package:diabeatthis/common/notifications/firebase_background_handler.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('opaque glucose signal routes only to the read-only handler', () async {
    var runs = 0;
    await routeFamilyFirebaseMessage(
      const RemoteMessage(data: {'type': 'glucose_available'}),
      initialize: () async {},
      glucose: () async {
        runs++;
      },
      chat: (_) async => fail('not chat'),
      meal: (_) async => fail('not meal'),
    );
    expect(runs, 1);
  });

  test(
    'unexpected fields are not consumed or passed into other handlers',
    () async {
      await routeFamilyFirebaseMessage(
        const RemoteMessage(data: {'type': 'glucose_available', 'mgDl': '126'}),
        initialize: () async {},
        glucose: () async => fail('unexpected push payload'),
        chat: (_) async => fail('not chat'),
        meal: (_) async => fail('not meal'),
      );
    },
  );
}
