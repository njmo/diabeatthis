import 'dart:async';

import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_ingredient_catalog_section.dart';
import 'package:diabeatthis/common/ingredient_catalog/catalog_ingredient.dart';
import 'package:diabeatthis/common/ingredient_catalog/catalog_search_page.dart';
import 'package:diabeatthis/common/ingredient_catalog/ingredient_catalog_providers.dart';
import 'package:diabeatthis/common/ingredient_catalog/ingredient_catalog_repository.dart';
import 'package:diabeatthis/common/ingredient_catalog/ingredient_identity.dart';
import 'package:diabeatthis/common/ingredient_catalog/ingredient_search_item.dart';
import 'package:diabeatthis/common/ingredient_catalog/widgets/ingredient_catalog_browser.dart';
import 'package:diabeatthis/core/domain/database.dart';
import 'package:diabeatthis/core/domain/model/carbs_label_mode.dart';
import 'package:diabeatthis/core/domain/model/ingredient.dart';
import 'package:diabeatthis/features/ingredients/data/drafts/ingredient_draft.dart';
import 'package:diabeatthis/features/ingredients/presentation/widgets/create_ingredient_sheet.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';
import 'caregiver_audit_fixture.dart';

class AuditIngredientCatalog implements IngredientCatalogRepository {
  final result = Completer<CatalogIngredient>();
  final results = <IngredientSearchItem>[];
  @override
  Future<CatalogSearchPage> search({
    required String query,
    required String languageCode,
    int limit = 20,
    String? cursor,
  }) async => CatalogSearchPage(items: results, releaseId: 'test');
  @override
  Future<CatalogIngredient> get(
    IngredientIdentity identity, {
    String languageCode = 'en',
  }) => result.future;
}

class CaregiverIngredientDatabase extends Fake
    implements Database, IngredientCreationAvailability {
  IngredientDraft? saved;

  @override
  bool get canCreateIngredient => true;

  @override
  Future<List<IngredientSearchItem>> searchIngredients(
    String query, {
    int limit = 20,
  }) async => [];

  @override
  Future<Ingredient> createIngredient(IngredientDraft draft) async {
    saved = draft;
    return Ingredient(
      id: 1,
      name: draft.name,
      carbsPer100g: draft.carbsPer100g,
      fatPer100g: draft.fatPer100g,
      fiberPer100g: draft.fiberPer100g,
      proteinPer100g: draft.proteinPer100g,
      nutritionConfidence: draft.nutritionConfidence,
      isReference: draft.isReference,
    );
  }
}

void main() {
  for (final hasMatch in [false, true]) {
    testWidgets(
      'caregiver can add an ingredient after searching by name (match: $hasMatch)',
      (tester) async {
        final fixture = CaregiverAuditFixture();
        addTearDown(fixture.close);
        final database = CaregiverIngredientDatabase();
        final catalog = AuditIngredientCatalog();
        const identity = IngredientIdentity(
          source: IngredientSource.firebase,
          sourceId: 'rice',
        );
        if (hasMatch) {
          catalog.results.add(
            const IngredientSearchItem(identity: identity, name: 'Golden rice'),
          );
          catalog.result.complete(
            const CatalogIngredient(
              identity: identity,
              name: 'Golden rice',
              englishName: null,
              revision: '1',
              carbsPer100g: 25,
              fiberPer100g: 2,
              fatPer100g: 1,
              proteinPer100g: 3,
              carbsLabelMode: CarbsLabelMode.eu,
            ),
          );
        }
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              applicationDeviceModeProvider.overrideWith(
                (_) async => ApplicationDeviceMode.caregiver,
              ),
              familyPlanningSessionProvider.overrideWith(
                (_, _) => fixture.family,
              ),
              googleAccountProvider.overrideWith(
                (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
              ),
              catalogRepositoryProvider.overrideWithValue(catalog),
              primaryDatabaseProvider.overrideWithValue(database),
            ],
            child: localizedMaterialApp(
              home: Scaffold(
                body: FamilyIngredientCatalogSection(
                  family: fixture.family,
                  rows: fixture.family.rows.values.toList(),
                  searchOnly: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithIcon(OutlinedButton, Icons.search));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'rice');
        await tester.pumpAndSettle(const Duration(milliseconds: 400));

        if (hasMatch) {
          await tester.tap(find.text('Golden rice'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Wybierz Golden rice'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Dodaj składnik'));
        } else {
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'Utwórz nowy składnik'),
          );
        }
        await tester.pumpAndSettle();
        expect(find.byType(CreateIngredientSheet), findsOneWidget);
        expect(database.saved, isNull);

        if (hasMatch) {
          await tester.tap(
            find.widgetWithText(FilledButton, 'Zapisz składnik'),
          );
          await tester.pumpAndSettle();
          expect(database.saved?.name, 'Golden rice');
          expect(database.saved?.carbsPer100g, 25);
        } else {
          expect(find.text('Wpisz ręcznie'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final during in ['picker', 'download', 'unchanged']) {
    testWidgets(
      during == 'unchanged'
          ? 'catalog opens the shared read-only preview for the current family'
          : 'catalog discards old family selection during $during',
      (tester) async {
        final fixture = CaregiverAuditFixture();
        addTearDown(fixture.close);
        final catalog = AuditIngredientCatalog();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              applicationDeviceModeProvider.overrideWith(
                (_) async => ApplicationDeviceMode.caregiver,
              ),
              familyPlanningSessionProvider.overrideWith(
                (_, _) => fixture.family,
              ),
              googleAccountProvider.overrideWith(
                (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
              ),
              catalogRepositoryProvider.overrideWithValue(catalog),
              databaseProvider.overrideWith(
                (ref) => throw StateError('No caregiver patient database'),
              ),
            ],
            child: localizedMaterialApp(
              home: Scaffold(
                body: FamilyIngredientCatalogSection(
                  family: fixture.family,
                  rows: fixture.family.rows.values.toList(),
                  searchOnly: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithIcon(OutlinedButton, Icons.search));
        await tester.pumpAndSettle();
        if (during == 'picker') {
          fixture.family.source = 'new-source';
          fixture.family.notifyListeners();
          await tester.pumpAndSettle();
        }
        const identity = IngredientIdentity(
          source: IngredientSource.firebase,
          sourceId: 'food',
        );
        Navigator.of(
          tester.element(find.byType(FamilyIngredientCatalogSection)),
        ).pop(
          const IngredientSearchItem(identity: identity, name: 'Old selection'),
        );
        await tester.pumpAndSettle();
        if (during == 'download') {
          fixture.family.source = 'new-source';
          fixture.family.notifyListeners();
        }
        if (during != 'picker') {
          catalog.result.complete(
            const CatalogIngredient(
              identity: identity,
              name: 'Old selection',
              englishName: null,
              revision: '1',
              carbsPer100g: 15,
              fiberPer100g: 2,
              fatPer100g: 1,
              proteinPer100g: 1,
              carbsLabelMode: CarbsLabelMode.eu,
            ),
          );
          await tester.pumpAndSettle();
        }
        final expected = during == 'unchanged' ? findsOneWidget : findsNothing;
        expect(find.byType(IngredientCatalogPreview), expected);
        expect(find.text('Old selection'), expected);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
