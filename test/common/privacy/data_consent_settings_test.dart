import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/privacy/data_consent.dart';
import 'package:diabeatthis/common/privacy/data_consent_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

Widget _settings() => ProviderScope(
  overrides: [googleAccountProvider.overrideWith((_) => Stream.value(null))],
  child: localizedMaterialApp(
    home: const Scaffold(
      body: SingleChildScrollView(child: DataConsentSettings()),
    ),
  ),
);

SwitchListTile _row(WidgetTester tester, DataConsentScope scope) =>
    tester.widget(find.byKey(ValueKey('data-consent-row-${scope.name}')));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('switching a consent on asks for it and records it', (
    tester,
  ) async {
    await tester.pumpWidget(_settings());
    await tester.pumpAndSettle();
    expect(_row(tester, DataConsentScope.backup).value, isFalse);

    await tester.tap(find.byKey(const ValueKey('data-consent-row-backup')));
    await tester.pumpAndSettle();
    final checkbox = find.byKey(const ValueKey('data-consent-checkbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pump();
    final accept = find.byKey(const ValueKey('data-consent-accept'));
    await tester.ensureVisible(accept);
    await tester.tap(accept);
    await tester.pumpAndSettle();

    expect(_row(tester, DataConsentScope.backup).value, isTrue);
    expect(await DataConsentStore().has(DataConsentScope.backup), isTrue);
    expect(_row(tester, DataConsentScope.ai).value, isFalse);
  });

  testWidgets('switching a consent off asks to confirm the withdrawal', (
    tester,
  ) async {
    await DataConsentStore().grant(DataConsentScope.ai);
    await tester.pumpWidget(_settings());
    await tester.pumpAndSettle();
    expect(_row(tester, DataConsentScope.ai).value, isTrue);

    await tester.tap(find.byKey(const ValueKey('data-consent-row-ai')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wróć'));
    await tester.pumpAndSettle();
    expect(_row(tester, DataConsentScope.ai).value, isTrue);

    await tester.tap(find.byKey(const ValueKey('data-consent-row-ai')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('data-consent-revoke-confirm')));
    await tester.pumpAndSettle();
    expect(_row(tester, DataConsentScope.ai).value, isFalse);
    final history = await DataConsentStore().history(
      DataConsentScope.ai,
      subject: 'local',
    );
    expect(history?.withdrawnAt, isNotNull);
  });
}
