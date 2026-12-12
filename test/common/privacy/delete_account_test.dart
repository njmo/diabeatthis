import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/privacy/data_consent.dart';
import 'package:diabeatthis/common/privacy/delete_account.dart';
import 'package:diabeatthis/common/privacy/delete_account_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'deletes on the server, withdraws cloud consent and signs out',
    () async {
      final consents = DataConsentStore();
      await consents.grant(DataConsentScope.cloud);
      final calls = <String>[];
      await DeleteAccount(
        callDelete: () async => calls.add('delete'),
        signOut: () async => calls.add('signOut'),
        consents: consents,
      )();
      expect(calls, ['delete', 'signOut']);
      expect(await consents.has(DataConsentScope.cloud), isFalse);
    },
  );

  test('a child with linked caregivers gets a specific failure', () async {
    var signedOut = false;
    final deleteAccount = DeleteAccount(
      callDelete: () async => throw const CallableFailure(
        'unavailable',
        rejectionCode: 'failed-precondition',
      ),
      signOut: () async => signedOut = true,
      consents: DataConsentStore(),
    );
    await expectLater(
      deleteAccount(),
      throwsA(
        isA<DeleteAccountException>().having(
          (error) => error.failure,
          'failure',
          DeleteAccountFailure.caregiversLinked,
        ),
      ),
    );
    expect(signedOut, isFalse);
  });

  test('transport errors stay signed in and report unavailable', () async {
    final deleteAccount = DeleteAccount(
      callDelete: () async => throw const CallableFailure('unavailable'),
      signOut: () async => fail('must not sign out'),
      consents: DataConsentStore(),
    );
    await expectLater(
      deleteAccount(),
      throwsA(
        isA<DeleteAccountException>().having(
          (error) => error.failure,
          'failure',
          DeleteAccountFailure.unavailable,
        ),
      ),
    );
  });

  testWidgets('confirmation requires acknowledging it cannot be undone', (
    tester,
  ) async {
    bool? confirmed;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => confirmed = await showDialog<bool>(
              context: context,
              builder: (_) => const DeleteAccountDialog(),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    final confirm = find.byKey(const ValueKey('delete-account-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('delete-account-understood')));
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
  });
}
