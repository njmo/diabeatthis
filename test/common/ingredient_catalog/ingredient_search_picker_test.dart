import 'package:diabeatthis/common/ingredient_catalog/ingredient_search_item.dart';
import 'package:diabeatthis/common/ingredient_catalog/unified_ingredient_search_use_case.dart';
import 'package:diabeatthis/common/ingredient_catalog/widgets/ingredient_search_picker.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'catalog_results_widget_test.dart';

void main() {
  testWidgets(
    'shared ingredient search shows saved results and confirms selection',
    (tester) async {
      IngredientSearchItem? result;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  onPressed: () async {
                    result = await showIngredientSearchPicker(
                      context,
                      onCreate: () {},
                      useCase: UnifiedIngredientSearchUseCase(
                        local: WidgetLocalCatalog(),
                        catalog: WidgetRemoteCatalog(),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Search ingredient'), findsWidgets);
      expect(find.text('Choose a product'), findsNothing);
      expect(find.text('Search by code'), findsOneWidget);
      expect(find.text('Search by photo'), findsOneWidget);
      expect(find.text('Create new ingredient'), findsOneWidget);
      await tester.tap(find.text('Mój ryż'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      await tester.tap(find.text('Select Mój ryż'));
      await tester.pumpAndSettle();
      expect(result?.localIngredientId, 5);
    },
  );
}
