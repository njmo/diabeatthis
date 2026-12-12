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

    await tester.tap(find.text('Jak przechowujemy Twoje dane'));
    await tester.pumpAndSettle();

    expect(find.text('Twoje dane'), findsOneWidget);
    expect(find.text('Chmura tylko po zalogowaniu'), findsOneWidget);
    expect(find.text('AI tylko na Twoje polecenie'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Pełna polityka prywatności'),
      200,
    );
    expect(find.text('Możesz je usunąć'), findsOneWidget);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(find.text('Twoje dane'), findsNothing);
  });
}
