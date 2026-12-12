import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/privacy/medical_disclaimer_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

Widget _app({String? uid}) => ProviderScope(
  overrides: [
    googleAccountProvider.overrideWith(
      (_) => Stream.value(uid == null ? null : GoogleAccount(uid: uid)),
    ),
  ],
  child: localizedMaterialApp(
    home: const MedicalDisclaimerGate(child: Text('app content')),
  ),
);

Future<void> _accept(WidgetTester tester) async {
  final checkbox = find.byKey(const ValueKey('medical-disclaimer-checkbox'));
  await tester.ensureVisible(checkbox);
  await tester.tap(checkbox);
  await tester.pump();
  final accept = find.byKey(const ValueKey('medical-disclaimer-accept'));
  await tester.ensureVisible(accept);
  await tester.tap(accept);
  await tester.pumpAndSettle();
}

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

    await _accept(tester);

    expect(find.byKey(const ValueKey('medical-disclaimer')), findsNothing);
    expect(find.text('app content'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getInt('medical_disclaimer_local_version'),
      currentMedicalDisclaimerVersion,
    );
    expect(prefs.getInt('medical_disclaimer_local_accepted_at'), isNotNull);
    expect(prefs.getStringList('consent_events_local'), [
      startsWith('medicalNotice|granted|$currentMedicalDisclaimerVersion|'),
    ]);
  });

  testWidgets('an older accepted version asks again', (tester) async {
    SharedPreferences.setMockInitialValues({
      'medical_disclaimer_local_version': currentMedicalDisclaimerVersion - 1,
      'medical_disclaimer_local_accepted_at': 1,
    });
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('medical-disclaimer')), findsOneWidget);
  });

  testWidgets(
    'the first account takes over the acceptance; another one confirms itself',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'medical_disclaimer_local_version': currentMedicalDisclaimerVersion,
        'medical_disclaimer_local_accepted_at': 1000,
      });
      await tester.pumpWidget(_app(uid: 'parent'));
      await tester.pumpAndSettle();
      expect(find.text('app content'), findsOneWidget);
      expect(find.byKey(const ValueKey('medical-disclaimer')), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('medical_disclaimer_parent_accepted_at'), 1000);
      expect(prefs.getStringList('consent_events_parent'), [
        'medicalNotice|granted|$currentMedicalDisclaimerVersion|1000',
      ]);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(_app(uid: 'other'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('medical-disclaimer')), findsOneWidget);
      await _accept(tester);
      expect(
        prefs.getInt('medical_disclaimer_other_version'),
        currentMedicalDisclaimerVersion,
      );
    },
  );
}
