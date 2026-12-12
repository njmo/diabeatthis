import 'package:diabeatthis/common/privacy/privacy_info_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  test('privacy policy link follows the UI language', () {
    expect(
      privacyPolicyUri(const Locale('pl')).toString(),
      'https://diabeatthis.app/privacy/',
    );
    expect(
      privacyPolicyUri(const Locale('en')).toString(),
      'https://diabeatthis.app/en/privacy/',
    );
  });

  testWidgets('button opens the data summary and it can be closed', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedMaterialApp(
        home: const Scaffold(body: Center(child: PrivacyInfoButton())),
      ),
    );

    await tester.tap(find.text('Jak chronimy Twoje dane'));
    await tester.pumpAndSettle();

    expect(find.text('Twoje dane'), findsOneWidget);
    expect(find.text('Udostępnianie rodzinie'), findsOneWidget);
    expect(find.text('Funkcje AI'), findsOneWidget);
    final close = find.widgetWithText(FilledButton, 'Zamknij');
    await tester.scrollUntilVisible(close, 200);
    expect(find.text('Twoje prawa'), findsOneWidget);
    expect(find.text('Ograniczenia aplikacji'), findsOneWidget);

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.text('Twoje dane'), findsNothing);
  });
}
