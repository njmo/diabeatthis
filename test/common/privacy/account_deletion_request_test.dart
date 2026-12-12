import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/l10n/generated/app_localizations_pl.dart';
import 'package:diabeatthis/common/privacy/account_deletion_request.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  test('deletion request email names the account and its ID', () {
    final uri = accountDeletionRequestUri(
      AppLocalizationsPl(),
      const GoogleAccount(uid: 'uid-123', email: 'rodzic@example.test'),
    );
    expect(uri.scheme, 'mailto');
    expect(uri.path, 'kontakt@diabeatthis.app');
    expect(uri.query, isNot(contains('+')));
    final query = Uri.splitQueryString(uri.query);
    expect(query['subject'], 'Usunięcie konta DiaBeatThis');
    expect(query['body'], contains('rodzic@example.test'));
    expect(query['body'], contains('uid-123'));
  });

  testWidgets('dialog explains the request and offers to write an email', (
    tester,
  ) async {
    bool? send;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => send = await showDialog<bool>(
              context: context,
              builder: (_) => const AccountDeletionRequestDialog(),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.textContaining('kontakt@diabeatthis.app'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('account-deletion-request-send')),
    );
    await tester.pumpAndSettle();
    expect(send, isTrue);
  });
}
