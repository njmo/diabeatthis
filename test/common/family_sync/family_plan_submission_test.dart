import 'dart:async';

import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart' show CallableFailure;
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/submit_family_plan_use_case.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('typed meal history does not compare consent with legacy headers', () {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final history =
        FamilyPlanningController(
            () => 'parent',
            FamilyPlanSubmissionStore(db),
            mealHistory: true,
            usesTypedRecords: true,
          )
          ..owner = 'child'
          ..source = 'source'
          ..cursor = 7;
    addTearDown(history.dispose);
    final signal = {
      'ownerUid': 'child',
      'sourceId': 'source',
      'sequence': 7,
    };
    expect(history.hasMirrorSequence(signal), isTrue);
    expect(history.hasMirrorSequence({...signal, 'sequence': 8}), isFalse);
    expect(
      history.hasMirrorSequence({...signal, 'sourceId': 'other'}),
      isFalse,
    );
  });

  test(
    'typed planning reads records without using legacy plan commands',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final controller = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        usesTypedRecords: true,
        readMirror:
            ({
              required account,
              required view,
              required after,
              required previousOwner,
              required previousSource,
            }) async => {
              'ownerUid': 'child',
              'sourceId': 'source',
              'records': [],
              'hasMore': false,
            },
        readPlanStatuses:
            ({required account, required owner, required source}) async =>
                throw StateError('Unexpected legacy plan status read'),
      );
      addTearDown(controller.dispose);
      await controller.refreshAndWait();
      expect(controller.complete, isTrue);
      expect(controller.failed, isFalse);
      expect(controller.plans, isEmpty);
      await expectLater(
        controller.submit(
          type: 'confirmActivity',
          targetId: 1,
          values: {},
          baseRows: [],
          expectedSource: 'source',
          expectedUid: 'parent',
        ),
        throwsStateError,
      );
    },
  );
  test(
    'caregiver home loads its records and plan statuses through the readers',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final calls = <String>[];
      final controller = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        view: () => {'view': 'home'},
        readMirror:
            ({
              required account,
              required view,
              required after,
              required previousOwner,
              required previousSource,
            }) async {
              calls.add(view!['view']! as String);
              return {
                'ownerUid': 'child',
                'sourceId': 'active',
                'sequence': 4,
                'records': [
                  {'kind': 'meals', 'id': '1'},
                ],
              };
            },
        readPlanStatuses:
            ({required account, required owner, required source}) async {
              expect((account, owner, source), ('parent', 'child', 'active'));
              calls.add('statuses');
              return {
                'ownerUid': owner,
                'sourceId': source,
                'plans': [
                  {'id': 'pending', 'status': 'pending'},
                ],
              };
            },
      );
      addTearDown(controller.dispose);
      await controller.refreshAndWait();
      expect(controller.failed, isFalse);
      expect(controller.rows.keys, ['meals/1']);
      expect(controller.plans.single['status'], 'pending');
      expect(calls, ['home', 'statuses']);
    },
  );

  test('SDK confirmation clears the durable plan without a callable', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final store = FamilyPlanSubmissionStore(db);
    final submission = SubmitFamilyPlanUseCase(
      store,
      (uid) => uid == 'parent',
      sendSdk: (uid, plan) async {
        expect(await store.pending(uid), plan);
        return {'id': plan['id'], 'status': 'pending'};
      },
    );
    final plan = await store.reserve('parent', {'id': 'queued'});
    final receipt = await submission.sendReserved('parent', plan);
    expect(receipt, {'id': 'queued', 'status': 'pending'});
    expect(await store.pending('parent'), isNull);
  });

  test(
    'meal history uses SDK pages without requesting legacy headers',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final calls = <String>[];
      final cursors = <String?>[];
      const next = 'sdk/child/source/3/older';
      final history = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        mealHistory: true,
        readPlanStatuses:
            ({required account, required owner, required source}) async {
              calls.add('statuses');
              return _emptyPlans(owner, source);
            },
        readMealHistory:
            ({
              required account,
              required query,
              required category,
              required cursor,
            }) async {
              expect(account, 'parent');
              cursors.add(cursor);
              final first = cursor == null;
              return {
                'ownerUid': 'child',
                'sourceId': 'source',
                'sequence': 3,
                'historyReady': true,
                'nextCursor': first ? next : null,
                'records': [
                  {'kind': 'meals', 'id': first ? '9' : '7'},
                ],
              };
            },
      );
      addTearDown(history.dispose);
      await history.refreshAndWait();
      await history.loadMoreMealHistory();
      expect(history.rows.keys, ['meals/9', 'meals/7']);
      expect(cursors, [null, next]);
      expect(calls, ['statuses']);
    },
  );

  test('a prefetched page cannot cross a child mirror source change', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final oldPage = Completer<Map<String, dynamic>>();
    var source = 'old';
    Map<String, dynamic> page(String source, {String? cursor, int meal = 1}) =>
        {
          'ownerUid': 'child',
          'sourceId': source,
          'sequence': 1,
          'historyReady': true,
          'nextCursor': cursor,
          'records': [
            {'kind': 'meals', 'id': '$meal'},
          ],
        };
    final history = FamilyPlanningController(
      () => 'parent',
      FamilyPlanSubmissionStore(db),
      mealHistory: true,
      readMealHistory:
          ({
            required account,
            required query,
            required category,
            required cursor,
          }) {
            if (cursor == 'old-next') return oldPage.future;
            return Future.value(
              source == 'old'
                  ? page(source, cursor: 'old-next')
                  : page(source, meal: 3),
            );
          },
      readPlanStatuses: _readEmptyPlans,
    );
    addTearDown(history.dispose);
    await history.refreshAndWait();
    final append = history.loadMoreMealHistory();
    source = 'new';
    await history.refreshMirrorForSignal({
      'ownerUid': 'child',
      'sourceId': source,
      'sequence': 1,
    });
    oldPage.complete(page('old', meal: 2));
    await append;
    expect(history.source, 'new');
    expect(history.rows.keys, ['meals/3']);
  });

  test(
    'meal history follows migration, prefetches one page and never loads full mirror',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final calls = <Object?>[];
      var migrationPages = 0;
      final history = FamilyPlanningController(
        () => 'parent',
        FamilyPlanSubmissionStore(db),
        mealHistory: true,
        readMealHistory:
            ({
              required account,
              required query,
              required category,
              required cursor,
            }) async {
              calls.add(cursor);
              final migrating = migrationPages++ < 2;
              final id = cursor == 'next' ? '2' : '1';
              return {
                'ownerUid': 'child',
                'sourceId': 'source',
                'sequence': 7,
                'historyReady': !migrating,
                'nextCursor': migrating
                    ? 'migration-$migrationPages'
                    : cursor == 'next'
                    ? null
                    : 'next',
                'records': [
                  if (!migrating)
                    {
                      'kind': 'meals',
                      'id': id,
                      'payload': {'id': int.parse(id)},
                    },
                ],
              };
            },
        readPlanStatuses: _readEmptyPlans,
      );
      addTearDown(history.dispose);
      await history.refreshAndWait();
      expect(history.rows.keys, ['meals/1']);
      expect(history.historyReady, isTrue);
      expect(history.historyHasMore, isTrue);
      expect(
        history.hasMirrorSequence({
          'ownerUid': 'child',
          'sourceId': 'source',
          'sequence': 7,
          'historyReady': true,
        }),
        isTrue,
      );
      expect(
        history.hasMirrorSequence({
          'ownerUid': 'child',
          'sourceId': 'source',
          'sequence': 8,
          'historyReady': true,
        }),
        isFalse,
      );
      await history.loadMoreMealHistory();
      expect(history.rows.keys, ['meals/1', 'meals/2']);
      expect(history.historyHasMore, isFalse);
      expect(calls, [null, 'migration-1', 'migration-2', 'next']);
    },
  );

  test(
    'a pending submission clears after its planning session is disposed',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      var disposed = false;
      final store = FamilyPlanSubmissionStore.lazy(() {
        if (disposed) throw StateError('Planning session disposed');
        return db;
      });
      final reserved = await store.reserve('parent', {'id': 'plan'});
      final requestStarted = Completer<void>();
      final response = Completer<Map<String, dynamic>>();
      final submission = SubmitFamilyPlanUseCase(
        store,
        (_) => !disposed,
        sendSdk: (_, _) {
          requestStarted.complete();
          return response.future;
        },
      ).sendReserved('parent', reserved);
      await requestStarted.future;
      disposed = true;
      response.complete({'id': 'plan', 'status': 'pending'});
      await submission;
      expect(await store.pending('parent'), isNull);
    },
  );

  test(
    'scoped controllers keep home plans and meal details separate',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      const source = 'source';
      final operations = <String>[];
      Future<Map<String, dynamic>> readMirror({
        required String account,
        required Map<String, Object?>? view,
        required int after,
        required String? previousOwner,
        required String? previousSource,
      }) async {
        operations.add(view!['view'] as String);
        final meal = view['view'] == 'meal';
        return {
          'ownerUid': 'child',
          'sourceId': source,
          'sequence': meal ? 20 : 10,
          'records': [
            {'kind': 'meals', 'id': '1'},
            if (meal) {'kind': 'mealIngredients', 'id': '2'},
          ],
        };
      }

      final store = FamilyPlanSubmissionStore(db);
      final home = FamilyPlanningController(
        () => 'parent',
        store,
        view: () => {'view': 'home'},
        readMirror: readMirror,
        readPlanStatuses:
            ({required account, required owner, required source}) async {
              operations.add('statuses');
              return _emptyPlans(owner, source);
            },
      );
      final details = FamilyPlanningController(
        () => 'parent',
        store,
        view: () => {'view': 'meal', 'mealId': 1},
        readMirror: readMirror,
      );
      addTearDown(home.dispose);
      addTearDown(details.dispose);
      await home.refreshAndWait();
      expect(operations, ['home', 'statuses']);
      await details.refreshAndWait(mirrorOnly: true);
      expect(operations.last, 'meal');
      expect(home.rows.keys, ['meals/1']);
      expect(home.cursor, 10);
      expect(details.rows.keys, ['meals/1', 'mealIngredients/2']);
      expect(details.cursor, 20);
      expect(home.complete && details.complete, isTrue);
    },
  );

  test('missing scoped reader leaves the mirror unavailable', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final controller = FamilyPlanningController(
      () => 'parent',
      FamilyPlanSubmissionStore(db),
      view: () => {'view': 'home'},
    );
    addTearDown(controller.dispose);
    await controller.refreshAndWait();
    expect(controller.failed, isTrue);
    expect(controller.rows, isEmpty);
  });

  test('a linked child without a published source is still waiting', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final controller = FamilyPlanningController(
      () => 'parent',
      FamilyPlanSubmissionStore(db),
      view: () => {'view': 'home'},
      usesTypedRecords: true,
      readMirror: ({
        required account,
        required view,
        required after,
        required previousOwner,
        required previousSource,
      }) async => null,
    );
    addTearDown(controller.dispose);
    await controller.refreshAndWait();
    expect(controller.complete, isFalse);
    expect(controller.failed, isFalse);
    expect(controller.busy, isFalse);
  });

  test('meal previews join startup and fetch only mirror deltas', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final startup = Completer<void>();
    var source = 'a' * 32;
    final afterValues = <int>[];
    var planReads = 0;
    final controller = FamilyPlanningController(
      () => 'parent',
      FamilyPlanSubmissionStore(db),
      readMirror:
          ({
            required account,
            required view,
            required after,
            required previousOwner,
            required previousSource,
          }) async {
            expect(view, isNull);
            afterValues.add(after);
            if (afterValues.length == 1) await startup.future;
            final start = previousSource == source ? after : 0;
            return {
              'ownerUid': 'child',
              'sourceId': source,
              'records': [
                {'kind': 'meals', 'id': source == 'a' * 32 ? '1' : '2'},
              ],
              'cursor': start + 1,
              'hasMore': false,
            };
          },
      readPlanStatuses:
          ({required account, required owner, required source}) async {
            planReads++;
            return _emptyPlans(owner, source);
          },
    );
    addTearDown(controller.dispose);

    final full = controller.refreshAndWait();
    final watch = controller.refreshAndWait(mirrorOnly: true);
    expect(watch, same(full));
    startup.complete();
    await watch;
    expect(controller.complete, isTrue);
    expect(afterValues, [0]);
    expect(planReads, 1);

    await controller.refreshAndWait(mirrorOnly: true);
    expect(afterValues, [0, 1]);
    expect(planReads, 1);
    expect(controller.rows.keys, ['meals/1']);

    source = 'b' * 32;
    await controller.refreshAndWait(mirrorOnly: true);
    expect(afterValues, [0, 1, 2]);
    expect(planReads, 2);
    expect(controller.rows.keys, ['meals/2']);
    expect(controller.complete, isTrue);
  });

  test(
    'ambiguous parent send is durable and reuses exact ID after reopening',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final source = 'a' * 32;
      final received = <Map>[];
      var attempts = 0;
      Future<Map<String, dynamic>> submitSdk(
        String account,
        String? owner,
        Map<String, dynamic> data,
      ) async {
        received.add(data);
        if (++attempts == 1) throw const CallableFailure('unavailable');
        return {'id': data['id'], 'status': 'pending'};
      }

      final store = FamilyPlanSubmissionStore(db);
      final first =
          FamilyPlanningController(
              () => 'parent',
              store,
              submitSdkPlan: submitSdk,
            )
            ..uid = 'parent'
            ..source = source
            ..complete = true;
      await expectLater(
        first.submit(
          type: 'planActivity',
          targetId: null,
          values: {
            'activityId': 1,
            'startedAt': 9999999999999,
            'durationMinutes': 30,
          },
          baseRows: [
            {
              'kind': 'activities',
              'id': '1',
              'revision': 1,
              'payload': {'id': 1},
              'deleted': false,
            },
          ],
          expectedSource: source,
          expectedUid: 'parent',
        ),
        throwsA(isA<CallableFailure>()),
      );
      expect(await store.pending('parent'), isNotNull);
      expect(await store.pending('different-parent'), isNull);
      first.dispose();
      final reopened = FamilyPlanningController(
        () => 'parent',
        store,
        submitSdkPlan: submitSdk,
        readMirror:
            ({
              required account,
              required view,
              required after,
              required previousOwner,
              required previousSource,
            }) async => {
              'ownerUid': 'child',
              'sourceId': source,
              'records': [],
              'cursor': 0,
              'hasMore': false,
            },
        readPlanStatuses: _readEmptyPlans,
      );
      addTearDown(reopened.dispose);
      await reopened.refresh();
      expect(received, hasLength(2));
      expect(received[0], received[1]);
      expect(await store.pending('parent'), isNull);
    },
  );
}

Map<String, dynamic> _emptyPlans(String? owner, String? source) => {
  'ownerUid': owner,
  'sourceId': source,
  'plans': <Object>[],
};

Future<Map<String, dynamic>> _readEmptyPlans({
  required String account,
  required String? owner,
  required String? source,
}) async => _emptyPlans(owner, source);
