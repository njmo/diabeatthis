import 'package:diabeatthis/common/privacy/medical_disclaimer_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

Widget _app() => ProviderScope(
  child: localizedMaterialApp(
    home: const MedicalDisclaimerGate(child: Text('app content')),
  ),
);

void main() {
  testWidgets('the app stays covered until the notice is accepted', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Zanim zaczniesz'), findsOneWidget);
    final accept = find.byKey(const ValueKey('medical-disclaimer-accept'));
    expect(tester.widget<FilledButton>(accept).onPressed, isNull);

    final checkbox = find.byKey(const ValueKey('medical-disclaimer-checkbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pump();
    await tester.ensureVisible(accept);
    await tester.tap(accept);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('medical-disclaimer')), findsNothing);
    expect(find.text('app content'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getInt('medical_disclaimer_version'),
      currentMedicalDisclaimerVersion,
    );
    expect(prefs.getInt('medical_disclaimer_accepted_at'), isNotNull);
  });

  testWidgets('an accepted notice is not shown again', (tester) async {
    SharedPreferences.setMockInitialValues({
      'medical_disclaimer_version': currentMedicalDisclaimerVersion,
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('medical-disclaimer')), findsNothing);
    expect(find.text('app content'), findsOneWidget);
  });

  testWidgets('an older accepted version asks again', (tester) async {
    SharedPreferences.setMockInitialValues({
      'medical_disclaimer_version': currentMedicalDisclaimerVersion - 1,
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('medical-disclaimer')), findsOneWidget);
  });
}
