import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/features/family_chat/notifications/family_chat_notifications_runtime.dart';
import 'package:diabeatthis/features/family_chat/presentation/models/family_chat_message_view_model.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/presentation/treatment_acceptance_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  tearDown(() => LanguageStrings.setSelectedLocale(null));

  for (final scenario in [
    (
      name: 'remote confirmed',
      message: <String, dynamic>{
        'treatmentResult': true,
        'treatmentRequestStatus': FamilyRequestStatus.confirmed,
      },
      expected: 'Dosłodzenie zostało już potwierdzone',
    ),
    (
      name: 'expired',
      message: <String, dynamic>{
        'treatmentRequestStatus': FamilyRequestStatus.expired,
      },
      expected: 'Prośba wygasła',
    ),
    (
      name: 'rejected',
      message: <String, dynamic>{
        'treatmentRequestStatus': FamilyRequestStatus.rejected,
      },
      expected: 'Prośba jest niedostępna. Nie zapisano dosłodzenia.',
    ),
  ]) {
    testWidgets('${scenario.name} reaches a non-writable sheet state', (
      tester,
    ) async {
      LanguageStrings.setSelectedLocale(const Locale('pl'));
      late FamilyChatTreatmentSheetPresentation presentation;
      await tester.pumpWidget(
        localizedMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  presentation = familyChatTreatmentSheetPresentation(
                    message: scenario.message,
                    validUntil: 5000,
                    serverNow: 1000,
                    recordedMealId: null,
                    locallyAcknowledged: false,
                    lockedQuantity: null,
                    authorized: true,
                    strings: LanguageStrings.current,
                  );
                  showTreatmentAcceptanceSheet(
                    context,
                    request: const FamilyChatLowTreatmentViewModel(
                      'QA Sok',
                      1,
                      8,
                    ),
                    unavailable: presentation.unavailable,
                    initialQuantity: presentation.initialQuantity,
                    quantityEditable: presentation.quantityEditable,
                    confirm: (_) async => fail('Unavailable request saved'),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text(scenario.expected), findsOneWidget);
      expect(find.byKey(const ValueKey('consumed-quantity')), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(presentation.unavailable, scenario.expected);
    });
  }

  testWidgets('executor locked quantity reaches the read-only save sheet', (
    tester,
  ) async {
    LanguageStrings.setSelectedLocale(const Locale('pl'));
    const lockedQuantity = 1.5;
    final presentation = familyChatTreatmentSheetPresentation(
      message: const {'treatmentRequestStatus': FamilyRequestStatus.pending},
      validUntil: 5000,
      serverNow: 1000,
      recordedMealId: null,
      locallyAcknowledged: false,
      lockedQuantity: lockedQuantity,
      authorized: true,
      strings: LanguageStrings.current,
    );
    final confirmed = <double>[];
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('QA Sok', 1, 8),
                initialQuantity: presentation.initialQuantity,
                quantityEditable: presentation.quantityEditable,
                unavailable: presentation.unavailable,
                confirm: (quantity) async => confirmed.add(quantity),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final input = tester.widget<TextFormField>(
      find.byKey(const ValueKey('consumed-quantity')),
    );
    expect(input.controller!.text, '1.5');
    expect(input.enabled, isFalse);
    await tester.tap(
      find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość'),
    );
    await tester.pumpAndSettle();
    expect(confirmed, [lockedQuantity]);
  });
}
