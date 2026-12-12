import 'dart:async';

import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_record_page.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

import '../../helpers/localized_material_app.dart';
import 'family_collection_fixtures.dart';

void main() {
  testWidgets('a consultation opens the full meal on its own backdrop', (
    tester,
  ) async {
    const fullSession = (uid: 'parent', home: false, mealId: 2, context: false);
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = familyCollectionFixtures();
    final contextOnly =
        FamilyPlanningController(
            () => 'parent',
            FamilyPlanSubmissionStore(db),
            view: () => {'view': 'meal', 'mealId': 2, 'context': true},
          )
          ..uid = 'parent'
          ..owner = 'child'
          ..source = 'source-a'
          ..complete = true;
    final full = FamilyPlanningController(
      () => 'parent',
      FamilyPlanSubmissionStore(db),
      view: () => {'view': 'meal', 'mealId': 2, 'context': false},
      readMirror:
          ({
            required account,
            required view,
            required after,
            required previousOwner,
            required previousSource,
          }) async => {
            'ownerUid': 'child',
            'sourceId': 'source-a',
            'records': [
              ...rows,
              mirrorRow('mealWizardLinks', 7, {'meal_id': 2}),
            ],
          },
    );
    addTearDown(contextOnly.dispose);
    addTearDown(full.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          googleAccountProvider.overrideWith(
            (_) => Stream.value(const GoogleAccount(uid: 'parent')),
          ),
          familyPlanningSessionProvider(fullSession).overrideWith((_) => full),
        ],
        child: localizedMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    FamilyRecordPage.open(context, contextOnly, 'meals', 2),
                child: const Text('Open from message'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open from message'));
    await tester.pumpAndSettle();
    expect(find.byType(ApplicationBackdrop), findsOneWidget);
    expect(find.text('Lunch'), findsOneWidget);
    expect(find.text('Powiązane wpisy zewnętrzne'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final scopeView in ['mealPlanning', 'ingredientCatalog']) {
    test('$scopeView becomes ready without legacy commands', () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final client = MockClient(
        (_) async => throw StateError('No calls expected'),
      );
      addTearDown(db.close);
      addTearDown(client.close);
      final family = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        view: () => {'view': scopeView},
        readMirror:
            ({
              required account,
              required view,
              required after,
              required previousOwner,
              required previousSource,
            }) async {
              expect(view, {'view': scopeView});
              return {
                'ownerUid': 'child',
                'sourceId': 'source-a',
                'records': scopeView == 'mealPlanning'
                    ? familyCollectionFixtures()
                    : const <Object>[],
              };
            },
        readPlanStatuses:
            ({required account, required owner, required source}) =>
                throw StateError(
                  'Scoped view must not read legacy command status',
                ),
      );
      addTearDown(family.dispose);
      await family.refreshAndWait();
      expect(family.complete, isTrue);
      expect(family.failed, isFalse);
      if (scopeView == 'mealPlanning') {
        expect(family.rows, contains('meals/2'));
      } else {
        expect(family.rows, isEmpty);
      }
    });
  }

  test(
    'a mirror response started before revocation cannot restore rows',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final client = MockClient(
        (_) async => throw StateError('No calls expected'),
      );
      addTearDown(db.close);
      addTearDown(client.close);
      final started = Completer<void>();
      final response = Completer<Map<String, dynamic>>();
      final family = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        view: () => {'view': 'meal', 'mealId': 2},
        readMirror:
            ({
              required account,
              required view,
              required after,
              required previousOwner,
              required previousSource,
            }) {
              started.complete();
              return response.future;
            },
      );
      addTearDown(family.dispose);
      final refresh = family.refreshAndWait();
      await started.future;
      family.markUnavailable();
      response.complete({
        'ownerUid': 'child',
        'sourceId': 'source-a',
        'records': familyCollectionFixtures(),
      });
      await refresh;
      expect(family.rows, isEmpty);
      expect(family.complete, isFalse);
      expect(family.failed, isTrue);
    },
  );

  for (final change in [
    'account',
    'source',
    'removed',
    'incomplete',
    'consent',
  ]) {
    testWidgets('open family preview clears immediately on $change change', (
      tester,
    ) async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      String? uid = 'parent';
      final transport = AuthenticatedCallableTransport(
        client: MockClient((_) async => throw StateError('No calls expected')),
        projectId: 'test',
        currentUid: () => uid,
        identity: () async =>
            const CallableIdentity('parent', 'token', 'check'),
      );
      final family =
          FamilyPlanningController(() => uid, FamilyPlanSubmissionStore(db))
            ..uid = uid
            ..owner = 'child'
            ..source = 'source-a'
            ..complete = true;
      for (final row in familyCollectionFixtures()) {
        family.rows['${row['kind']}/${row['id']}'] = row;
      }
      family.rows['mealIngredients/77'] = {
        'kind': 'mealIngredients',
        'id': '77',
        'deleted': true,
        'payload': null,
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            googleAccountProvider.overrideWith(
              (_) => Stream.value(const GoogleAccount(uid: 'parent')),
            ),
            databaseProvider.overrideWith(
              (_) => throw StateError('Read-only page accessed database'),
            ),
          ],
          child: localizedMaterialApp(
            home: FamilyRecordPage(family: family, kind: 'meals', id: 2),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lunch'), findsOneWidget);
      if (change == 'account') uid = null;
      if (change == 'source') family.source = 'source-b';
      if (change == 'removed') family.clear();
      if (change == 'incomplete') family.complete = false;
      if (change == 'consent') {
        family.markUnavailable();
      } else {
        family.notifyListeners();
      }
      await tester.pumpAndSettle();
      expect(find.text('Lunch'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      family.dispose();
      transport.client.close();
    });
  }
}
