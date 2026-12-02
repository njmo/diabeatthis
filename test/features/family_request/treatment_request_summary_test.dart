import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/presentation/treatment_request_summary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  const treatment = TreatmentRequestDetails(
    foodName: 'Sok jabłkowy',
    quantity: 2,
    unit: 'piece',
    carbohydrates: 16,
  );

  Future<void> pump(
    WidgetTester tester,
    FamilyRequestStatus status, {
    bool isRecipient = false,
    double? eaten,
    Duration validFor = const Duration(minutes: 20),
    VoidCallback? onRespond,
    VoidCallback? onOpenIngredient,
  }) {
    final now = DateTime.now();
    return tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          // The chat bubble sizes its content with IntrinsicWidth.
          body: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 316),
              child: IntrinsicWidth(
                child: TreatmentRequestSummary(
                  request: FamilyRequest(
                    address: (familyId: 'f', requestId: 'r'),
                    sender: (uid: 'caregiver', epoch: 'a'),
                    recipient: (uid: 'child', epoch: 'b'),
                    createdAt: now,
                    expiresAt: now.add(validFor),
                    status: status,
                    details: treatment,
                    result: eaten == null
                        ? null
                        : TreatmentRequestResult(quantity: eaten),
                    resolvedAt: DateTime(now.year, now.month, now.day, 14, 5),
                  ),
                  treatment: treatment,
                  isRecipient: isRecipient,
                  onRespond: onRespond,
                  onOpenIngredient: onOpenIngredient,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('caregiver sees the eaten amount next to the request', (
    tester,
  ) async {
    await pump(tester, FamilyRequestStatus.confirmed, eaten: 1.5);
    expect(find.text('Prośba: 2 szt. · 16 g węglowodanów'), findsOneWidget);
    expect(find.text('Dziecko zjadło'), findsOneWidget);
    expect(find.text('1,5 szt. · 12 g węglowodanów'), findsOneWidget);
    expect(find.text('Inna ilość niż w prośbie'), findsOneWidget);
    expect(find.text('Odpowiedź: 14:05'), findsOneWidget);
  });

  testWidgets('the requested amount is not flagged as different', (
    tester,
  ) async {
    await pump(tester, FamilyRequestStatus.confirmed, eaten: 2);
    expect(find.text('Inna ilość niż w prośbie'), findsNothing);
  });

  testWidgets('a declined request never looks like an eaten one', (
    tester,
  ) async {
    await pump(tester, FamilyRequestStatus.rejected);
    expect(find.text('Dziecko czuje się dobrze'), findsOneWidget);
    expect(
      find.text('Prośba odrzucona. Nie zapisano dosłodzenia.'),
      findsOneWidget,
    );
    expect(find.text('Dziecko zjadło'), findsNothing);
  });

  testWidgets('child can respond only while the request is open', (
    tester,
  ) async {
    var responses = 0;
    await pump(
      tester,
      FamilyRequestStatus.pending,
      isRecipient: true,
      onRespond: () => responses++,
    );
    expect(find.text('Czeka na Twoją decyzję'), findsOneWidget);
    await tester.tap(find.text('Przejdź do prośby'));
    expect(responses, 1);

    await tester.pumpWidget(const SizedBox());
    await pump(
      tester,
      FamilyRequestStatus.pending,
      isRecipient: true,
      validFor: const Duration(minutes: -1),
      onRespond: () => responses++,
    );
    expect(find.text('Prośba wygasła'), findsOneWidget);
    expect(find.text('Przejdź do prośby'), findsNothing);
  });

  testWidgets('processing is not shown as eaten', (tester) async {
    await pump(tester, FamilyRequestStatus.processing);
    expect(
      find.text('Zjedzenie nie jest jeszcze potwierdzone.'),
      findsOneWidget,
    );
    expect(find.text('Dziecko zjadło'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ingredient link appears only for a linked ingredient', (
    tester,
  ) async {
    var opened = 0;
    await pump(
      tester,
      FamilyRequestStatus.confirmed,
      eaten: 2,
      onOpenIngredient: () => opened++,
    );
    await tester.tap(find.byIcon(Icons.open_in_new_rounded));
    expect(opened, 1);
    await pump(tester, FamilyRequestStatus.confirmed, eaten: 2);
    expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
  });
}
