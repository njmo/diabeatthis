import 'package:diabeatthis/features/family_request/presentation/treatment_request_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  testWidgets('quick choices refresh after editing without reopening', (
    tester,
  ) async {
    const shortcut = FamilyChatFoodChoice(
      name: 'Nowy skrót',
      unit: 'piece',
      carbsPerUnit: 10,
      quickShortcut: true,
    );
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentRequestForm(
                context,
                foods: const [],
                onEdit: () async => const [shortcut],
                pickIngredient: (_) async => null,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text(shortcut.name), findsNothing);
    await tester.tap(find.text('Edytuj'));
    await tester.pumpAndSettle();
    expect(find.text(shortcut.name), findsOneWidget);
  });

  testWidgets('weight-based product computes read-only carbohydrates', (
    tester,
  ) async {
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTreatmentRequestForm(
                context,
                foods: const [],
                pickIngredient: (_) async => const FamilyChatFoodChoice(
                  name: 'QA product',
                  unit: 'g',
                  carbsPerUnit: .2,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    final weight = find.widgetWithText(TextFormField, 'Masa jednej sztuki (g)');
    final carbs = find.widgetWithText(TextFormField, 'Węglowodany');
    EditableText carbsField() => tester.widget(
      find.descendant(of: carbs, matching: find.byType(EditableText)),
    );
    expect(carbsField().readOnly, isTrue);
    expect(carbsField().controller.text, isEmpty);

    await tester.enterText(weight, '10');
    await tester.pump();
    final grams = double.parse(
      carbsField().controller.text.replaceAll(',', '.'),
    );
    expect(grams, 2);
  });
}
