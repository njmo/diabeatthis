import 'package:diabeatthis/common/privacy/family_sharing_enabled_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  testWidgets('confirms what the family sees and how to stop it', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => FamilySharingEnabledDialog.show(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Udostępnianie rodzinie włączone'), findsOneWidget);
    expect(find.textContaining('Glukoza i insulina'), findsOneWidget);
    expect(find.textContaining('Ustawienia → Twoje dane'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('family-sharing-enabled-ok')));
    await tester.pumpAndSettle();
    expect(find.byType(FamilySharingEnabledDialog), findsNothing);
  });
}
