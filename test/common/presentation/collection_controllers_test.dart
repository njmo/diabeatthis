import 'package:diabeatthis/common/app_mode/application_permissions.dart';
import 'package:diabeatthis/common/family_sync/family_activity_history_reader.dart';
import 'package:diabeatthis/common/family_sync/family_catalog_reader.dart';
import 'package:diabeatthis/common/family_sync/family_meal_history_reader.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal/meal_category.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/activities_controller.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/activity_history_provider.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/ingredients_controller.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/meal_history_provider.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/meals_controller.dart';
import 'package:diabeatthis/common/presentation/collections/models/collection_state.dart';
import 'package:diabeatthis/common/presentation/collections/views/activities_view.dart';
import 'package:diabeatthis/common/presentation/collections/views/activity_history.dart';
import 'package:diabeatthis/common/presentation/collections/views/ingredients_view.dart';
import 'package:diabeatthis/common/presentation/collections/views/meal_history_view.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';
import 'family_collection_fixtures.dart';

void main() {
  test(
    'caregiver controllers include future logs and filter by activity',
    () {
      final rows = familyCollectionFixtures();
      rows.add({...rows.first, 'id': '9', 'deleted': true});
      rows.add(
        mirrorRow('activityLogs', 10, {
          'activity_id': 5,
          'started_at': DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
        }),
      );
      final ingredients = familyIngredientCatalog(rows, query: 'FARM');
      expect(ingredients.single.name, 'Apple');
      expect(familyIngredientCatalog(rows, query: 'missing'), isEmpty);
      final meals = MealsController(
        state: CollectionState(items: familyMealHistory(rows)),
        open: null,
        onRetry: () {},
      );
      expect(meals.delete, isNull);
      rows.add(
        mirrorRow('activityOccurrences', 11, {
          'activity_log_id': 6,
          'duration_minutes': 25,
        }),
      );
      final logs = familyActivityHistory(rows, activityId: 5);
      expect(logs.map((log) => log.id), [10, 6]);
      expect(logs.last.durationMinutes, 25);
      expect(familyActivityHistory(rows, activityId: 999), isEmpty);
    },
  );

  for (final caregiver in [false, true]) {
    testWidgets(
      'all four common views work with ${caregiver ? 'caregiver' : 'patient'} controllers',
      (tester) async {
        final rows = familyCollectionFixtures();
        var opened = 0;
        var retried = 0;
        void retry() => retried++;
        final ingredients = IngredientsController(
          state: CollectionState(items: familyIngredientCatalog(rows)),
          open: (_) => opened++,
          onRetry: retry,
        );
        final meals = MealsController(
          state: CollectionState(items: familyMealHistory(rows)),
          open: (_) => opened++,
          onRetry: retry,
          delete: caregiver ? null : (_) async => false,
        );
        final activities = ActivitiesController(
          state: CollectionState(items: familyActivityCatalog(rows)),
          open: (_) => opened++,
          onRetry: retry,
        );
        final mealRequests = <MealHistoryRequest>[];
        final mealFilters = <MealHistoryRequest>[];
        final search = TextEditingController();
        addTearDown(search.dispose);
        Future<void> mount(Widget child) async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                permissionsProvider.overrideWithValue(
                  caregiver
                      ? ApplicationPermissions.caregiver
                      : ApplicationPermissions.child,
                ),
                activityHistoryReaderProvider.overrideWithValue(
                  (_, activityId) => (
                    items: familyActivityHistory(rows, activityId: activityId),
                    loading: false,
                    failed: false,
                    retry: retry,
                  ),
                ),
                databaseProvider.overrideWith(
                  (_) => throw StateError('UI must not open a database'),
                ),
                mealHistoryReaderProvider.overrideWithValue((_, request) {
                  mealRequests.add(request);
                  return meals;
                }),
              ],
              child: localizedMaterialApp(home: Scaffold(body: child)),
            ),
          );
          await tester.pumpAndSettle();
        }

        await mount(
          IngredientListContent.controlled(
            controller: ingredients,
            queryController: search,
            onQueryChanged: (_) {},
          ),
        );
        await tester.tap(find.text('Apple'));
        expect(opened, 1);
        await mount(
          MealHistoryView(
            open: meals.open!,
            onFilterChanged: mealFilters.add,
            recordAction: const Text('Record meal'),
            delete: (_) async => false,
          ),
        );
        expect(mealRequests.single.filter.isEmpty, isTrue);
        expect(
          find.text('Record meal'),
          caregiver ? findsNothing : findsOneWidget,
        );
        await tester.tap(find.text('Lunch'));
        expect(opened, 2);
        expect(
          find.byType(Dismissible),
          caregiver ? findsNothing : findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), '  pasta  ');
        await tester.pumpAndSettle();
        final field = find.byType(DropdownButtonFormField<MealCategory>);
        final lang = tester.element(field).lang;
        await tester.tap(field);
        await tester.pumpAndSettle();
        await tester.tap(find.text(lang.mealCategoryBreakfast).last);
        await tester.pumpAndSettle();
        expect(mealFilters.last, mealRequests.last);
        expect(mealFilters.last.category, 'breakfast');
        expect(mealFilters.last.filter.query, 'pasta');
        await mount(ActivitiesView(controller: activities));
        await tester.tap(find.text('Swimming'));
        expect(opened, 3);
        await mount(
          ActivityHistory(open: (_) => opened++, delete: (_) async => false),
        );
        await tester.tap(find.text('Swimming'));
        expect(opened, 4);
        expect(
          find.byType(Dismissible),
          caregiver ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        expect(retried, 0);
      },
    );
  }

  test('patient pagination delegates to the existing source', () {
    var pages = 0;
    final controller = MealsController(
      state: const CollectionState(items: [], hasMore: true),
      open: null,
      delete: null,
      onLoadMore: () => pages++,
      onRetry: () {},
    );
    controller.loadMore();
    expect(pages, 1);
    expect(controller.state.hasMore, isTrue);
  });
}
