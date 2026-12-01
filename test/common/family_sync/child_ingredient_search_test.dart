import 'package:diabeatthis/common/family_sync/child_ingredient_search_repository.dart';
import 'package:diabeatthis/common/family_sync/presentation/show_family_ingredient_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';
import '../../helpers/test_child_ingredient_reader.dart';
import 'family_meal_plan_form_test.dart' show FamilyPlanTestCatalog;

const childResult = {
  'kind': 'ingredients',
  'id': '12',
  'payload': {
    'name': 'Fantasia Maltesers',
    'brand': 'Danone',
    'carbs_per_100g': 14,
    'fat_per_100g': 3,
    'protein_per_100g': 2,
    'fiber_per_100g': 1,
  },
};

ChildIngredientSearchRepository repository(TestChildIngredientReader reader) =>
    ChildIngredientSearchRepository(
      reader: reader,
      caregiverUid: 'parent',
      childUid: 'child',
      isCurrent: () => true,
    );

void main() {
  test(
    'chat uses the shared family shortcuts and respects an empty list',
    () async {
      final local = repository(
        TestChildIngredientReader(
          onShortcuts: (_) => fail('Unexpected mirror shortcuts read'),
          onEntity: (kind, id) => switch ((kind, id)) {
            ('ingredients', 12) => childResult,
            ('ingredientPortions', '12_3') => {
              'kind': 'ingredientPortions',
              'payload': {'grams_per_portion': 25},
            },
            _ => null,
          },
        ),
      );
      final result = await local.quickFoods(
        readSettings: (source) async {
          expect(source, 'source');
          return [
            {
              'ingredientId': 12,
              'portionId': 3,
              'name': 'Test shortcut',
              'amount': 2,
            },
          ];
        },
      );
      expect(result.items.single['gramsPerUnit'], 25);
      expect(result.items.single['amount'], 2);
      expect(result.canEdit, isTrue);
      expect(
        (await local.quickFoods(readSettings: (_) async => [])).items,
        isEmpty,
      );
    },
  );

  testWidgets('chat picker searches the child mirror after a typing pause', (
    tester,
  ) async {
    final queries = <Object?>[];
    final local = repository(
      TestChildIngredientReader(
        onPrefix: (prefix, after) {
          queries.add(prefix);
          return [childResult];
        },
      ),
    );
    ChildIngredientSearchItem? selected;
    await tester.pumpWidget(
      ProviderScope(
        child: localizedMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  final item = await showFamilyIngredientSearchPicker(
                    context,
                    local: local,
                    catalog: FamilyPlanTestCatalog(),
                    queryDebounce: const Duration(milliseconds: 500),
                  );
                  selected = item as ChildIngredientSearchItem?;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'fan');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField), 'fantasia');
    await tester.pump(const Duration(milliseconds: 499));
    expect(queries, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(queries, ['fantasia']);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fantasia Maltesers'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wybierz Fantasia Maltesers'));
    await tester.pumpAndSettle();
    expect(selected?.ingredient.carbsPer100g, 14);
  });

  test('search selects the longest folded prefix and rechecks scope', () async {
    late final TestChildIngredientReader reader;
    reader = TestChildIngredientReader(
      onPrefix: (prefix, after) {
        expect(prefix, 'fant');
        expect(after, isNull);
        reader.ownerUid = 'other';
        return [childResult];
      },
    );
    await expectLater(repository(reader).search('ŁAK fant'), throwsStateError);
  });

  test('search matches compatibility forms and macrons', () async {
    final local = repository(
      TestChildIngredientReader(
        onPrefix: (prefix, _) {
          expect(prefix, 'maori');
          return [
            {
              ...childResult,
              'payload': {
                ...childResult['payload'] as Map,
                'name': 'Māori ＡＰＰＬＥ',
              },
            },
          ];
        },
      ),
    );
    final items = await local.search('Ｍāｏｒｉ apple');
    expect(items.single.name, 'Māori ＡＰＰＬＥ');
  });

  test('search rejects a different child scope', () async {
    final local = repository(TestChildIngredientReader(ownerUid: 'other'));
    await expectLater(local.search('fantasia'), throwsStateError);
  });

  test('shortcut edit rows reject another child scope', () async {
    final local = repository(TestChildIngredientReader(ownerUid: 'other'));
    await expectLater(local.quickTreatmentEditorRows(), throwsStateError);
  });
}
