import 'dart:async';

import 'package:diabeatthis/features/family_chat/presentation/models/family_chat_message_view_model.dart';
import 'package:diabeatthis/features/family_request/presentation/treatment_acceptance_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  testWidgets('feeling fine reports without confirming consumption', (
    tester,
  ) async {
    var reports = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                confirm: (_) async => fail('Consumption must not be recorded'),
                feelFine: () async {
                  reports++;
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Czuję się dobrze'));
    await tester.pumpAndSettle();
    expect(reports, 1);
    expect(find.textContaining('Sok'), findsNothing);
  });

  testWidgets('an unavailable request shows the food without a save action', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                unavailable: 'Prośba wygasła',
                confirm: (_) async => fail('Unavailable request was accepted'),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Sok'), findsOneWidget);
    expect(find.text('Prośba wygasła'), findsOneWidget);
    expect(find.byKey(const ValueKey('consumed-quantity')), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets(
    'opening shows the requested food and requires an explicit save',
    (tester) async {
      final result = Completer<void>();
      final confirmed = <double>[];
      await tester.pumpWidget(
        localizedMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTreatmentAcceptanceSheet(
                  context,
                  request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                  confirm: (quantity) async {
                    confirmed.add(quantity);
                    await result.future;
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Sok'), findsOneWidget);
      expect(confirmed, isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('consumed-quantity')),
        '1,5',
      );
      await tester.tap(
        find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość'),
      );
      await tester.pumpAndSettle();
      expect(confirmed, [1.5]);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      result.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Sok'), findsNothing);
    },
  );

  testWidgets('a changed quantity refreshes the frozen nutrition summary', (
    tester,
  ) async {
    final confirmed = <double>[];
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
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
    await tester.enterText(
      find.byKey(const ValueKey('consumed-quantity')),
      '1,5',
    );
    await tester.pump();
    expect(find.text('12,0 g węglowodanów · zapis 12 g'), findsOneWidget);
    await tester.tap(
      find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość'),
    );
    await tester.pumpAndSettle();
    expect(confirmed, [1.5]);
  });

  testWidgets('a restored amount is shown read only and saved as captured', (
    tester,
  ) async {
    final confirmed = <double>[];
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                initialQuantity: 1.5,
                quantityEditable: false,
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
    final quantity = tester.widget<TextFormField>(
      find.byKey(const ValueKey('consumed-quantity')),
    );
    expect(quantity.controller!.text, '1.5');
    expect(quantity.enabled, isFalse);
    await tester.tap(
      find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość'),
    );
    await tester.pumpAndSettle();
    expect(confirmed, [1.5]);
  });

  testWidgets('a failed save stays open and can be retried', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                confirm: (_) async {
                  attempts++;
                  if (attempts == 1) throw StateError('offline');
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(
      find.text(
        'Nie zapisano dosłodzenia. Sprawdź połączenie i spróbuj ponownie.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Sok'), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.textContaining('Sok'), findsNothing);
  });

  testWidgets('stale authorization prevents a consumption save', (
    tester,
  ) async {
    var saves = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentAcceptanceSheet(
                context,
                request: const FamilyChatLowTreatmentViewModel('Sok', 1, 8),
                isCurrent: () => false,
                confirm: (_) async => saves++,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(FilledButton, 'Zjadłem — zapisz tę ilość'),
    );
    await tester.pumpAndSettle();
    expect(saves, 0);
    expect(
      find.text('Prośba jest niedostępna. Nie zapisano dosłodzenia.'),
      findsOneWidget,
    );
    expect(find.textContaining('Sok'), findsOneWidget);
  });
}
