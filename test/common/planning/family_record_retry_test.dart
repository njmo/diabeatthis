import 'package:diabeatthis/common/app_mode/application_permissions.dart';
import 'package:diabeatthis/common/family_sync/family_meal_history_reader.dart';
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/family_planning_view.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_collections_body.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_plan_status_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/presentation/collections/controllers/meal_history_provider.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a caregiver without meal edit permission cannot retry a rejected edit',
    (tester) async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final family = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
      );
      addTearDown(family.dispose);
      family.rows['meals/7'] = {
        'kind': 'meals',
        'id': '7',
        'payload': {
          'id': 7,
          'name': 'Original',
          'status': 'planned',
          'purpose': 'meal',
          'planned_at': DateTime.now().millisecondsSinceEpoch,
        },
      };
      family.plans = [
        {
          'type': 'updateMeal',
          'targetId': 7,
          'status': 'rejected',
          'createdAt': 1,
          'values': {
            'name': 'Proposed name',
            'plannedAt': 123,
            'ingredients': [],
          },
        },
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mealHistoryReaderProvider.overrideWithValue(
              familyMealHistoryReader(family),
            ),
            permissionsProvider.overrideWithValue(
              const ApplicationPermissions(canCreateMeal: true),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: FamilyCollectionsBody(
                family: family,
                view: FamilyPlanningView.meals,
                enabled: true,
                edit: (type, {targetId, initial}) async =>
                    fail('Unexpected meal edit: $type'),
                mealValues: (_) => {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final language = AppLocalizations.of(
        tester.element(find.byType(FamilyCollectionsBody)),
      );
      expect(find.text(language.familyPlanRejected), findsOneWidget);
      expect(find.text(language.familyPlanRetry), findsNothing);
      expect(find.text(language.familyPlanEdit), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'targeted activity retry preserves type target and requested start',
    () async {
      final plans = <Map<String, dynamic>>[
        {
          'type': 'moveActivity',
          'targetId': 9,
          'status': 'rejected',
          'createdAt': 1,
          'values': {'startedAt': 123},
        },
      ];
      Map<String, dynamic>? sent;
      final retry = familyPlanRetryForRecord(plans, 'activityOccurrences', 9, (
        type, {
        targetId,
        initial,
      }) async {
        expect(type, 'moveActivity');
        expect(targetId, 9);
        sent = initial;
      });
      retry!();
      await Future<void>.delayed(Duration.zero);
      expect(sent, {'startedAt': 123});
    },
  );
}
