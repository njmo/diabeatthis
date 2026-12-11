import 'package:diabeatthis/common/family_sync/firestore_caregiver_domain_writes.dart';
import 'package:diabeatthis/common/family_sync/typed_caregiver_operation_receiver.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_caregiver_operation_inbox.dart';

const _scope = TypedFamilyMirrorScope(
  ownerUid: 'child',
  sourceId: 'source',
  consentRevision: 1,
);

const _ingredient = <String, Object?>{
  'name': '  Oat flakes ',
  'brand': null,
  'barcode': null,
  'isReference': false,
  'carbsLabelMode': 'eu',
  'carbsPer100g': 60.0,
  'fatPer100g': 7.0,
  'proteinPer100g': 13.0,
  'fiberPer100g': 10.0,
  'nutritionConfidence': 1.0,
  'iconAssetPath': null,
};

CaregiverDomainOperation _operation(
  String operationId, {
  String authorUid = 'caregiver',
  int consentRevision = 1,
  String kind = 'ingredient',
  Map<String, Object?> payload = _ingredient,
  int? id,
}) => CaregiverDomainOperation(
  operationId: operationId,
  authorUid: authorUid,
  consentRevision: consentRevision,
  kind: kind,
  payload: payload,
  id: id,
);

void main() {
  late DatabaseImpl db;
  late TestCaregiverOperationInbox inbox;
  late TypedCaregiverOperationReceiver receiver;

  Future<bool> allowed() async => true;

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    await db.customStatement('''
      UPDATE family_sync_identity
      SET owner_uid='child', source_id='source', enabled=1, enabled_revision=1
      WHERE singleton=1
      ''');
    inbox = TestCaregiverOperationInbox();
    receiver = TypedCaregiverOperationReceiver(inbox: inbox, db: db);
  });
  tearDown(() => db.close());

  for (final action in [
    'skipActivity',
    'confirmActivity',
    'moveActivity',
    'stale',
  ]) {
    test('typed occurrence edit handles $action', () async {
      await db.customStatement(
        "INSERT INTO activity(id,name,percentage_pre,percentage_post) VALUES(1,'Test',20,30)",
      );
      final tomorrow = DateTime.now()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch;
      await db.customStatement(
        "INSERT INTO activity_occurrence(id,activity_id,started_at,action_at,confirmation_mode) VALUES(1,1,?,?,'before')",
        [tomorrow, tomorrow],
      );
      final store = TypedFamilyMirrorStore(db);
      final version = (await store.pending(
        _scope,
      )).singleWhere((change) => change.kind == 'activityOccurrences');
      expect(await store.acknowledge(_scope, version), isTrue);
      final moved = tomorrow + const Duration(hours: 2).inMilliseconds;
      if (action == 'stale') {
        await db.customStatement(
          'UPDATE activity_occurrence SET started_at=? WHERE id=1',
          [moved],
        );
      }
      inbox.add(
        _operation(
          'occurrence-edit',
          kind: 'activityOccurrences',
          payload: {
            'edit': {
              'id': 1,
              'mirrorId': version.mirrorId ?? version.id,
              'changeToken': version.token,
            },
            'action': action == 'stale' ? 'skipActivity' : action,
            if (action == 'moveActivity') 'startedAt': moved,
          },
        ),
      );
      final applied = await receiver.receivePending(_scope, permitted: allowed);
      final occurrence = await db.select(db.activityOccurrence).getSingle();
      if (action == 'stale') {
        expect(applied, 0);
        expect(inbox.rejected, {'occurrence-edit'});
        expect(inbox.bound, isEmpty);
        expect(occurrence.startedAt, moved);
        expect(occurrence.status, 'pending');
        return;
      }
      expect(applied, 1);
      expect(inbox.bound['occurrence-edit'], 1);
      expect(occurrence.startedAt, action == 'moveActivity' ? moved : tomorrow);
      expect(occurrence.status, switch (action) {
        'skipActivity' => 'skipped',
        'confirmActivity' => 'planned',
        _ => 'pending',
      });
      if (action == 'confirmActivity') {
        expect(occurrence.activityLogId, isNotNull);
      }
      expect(
        (await db
                .customSelect(
                  'SELECT occurrence_id FROM family_plan_notification_cancellations WHERE cleared=0',
                )
                .getSingle())
            .read<int>('occurrence_id'),
        1,
      );
    });
  }

  test('recording a missed occurrence links a finished log once', () async {
    final now = DateTime.now();
    final start = now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch;
    final end = now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch;
    await db.customStatement(
      "INSERT INTO activity(id,name,percentage_pre,percentage_post) VALUES(1,'Walk',20,30)",
    );
    await db.customStatement(
      "INSERT INTO activity_occurrence(id,activity_id,started_at,action_at,confirmation_mode,status) "
      "VALUES(1,1,?,?,'before','missed')",
      [start, start],
    );
    final mirror = TypedFamilyMirrorStore(db);
    final version = (await mirror.pending(
      _scope,
    )).singleWhere((row) => row.kind == 'activityOccurrences');
    expect(await mirror.acknowledge(_scope, version), isTrue);
    final request = <String, Object?>{
      'action': 'recordActivityHistory',
      'edit': {
        'id': 1,
        'mirrorId': version.mirrorId ?? version.id,
        'changeToken': version.token,
      },
      'startedAt': start,
      'endedAt': end,
    };
    inbox.add(
      _operation('record', kind: 'activityOccurrences', payload: request),
    );
    inbox.failBind = true;
    await expectLater(
      receiver.receivePending(_scope, permitted: allowed),
      throwsA(isA<TestCaregiverBindFailure>()),
    );
    inbox.failBind = false;
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    expect(inbox.bound['record'], 1);
    final log = await db.select(db.activityLog).getSingle();
    final occurrence = await db.select(db.activityOccurrence).getSingle();
    expect(log.activityId, 1);
    expect(log.startedAt, start);
    expect(log.endedAt, end);
    expect(occurrence.status, 'recorded');
    expect(occurrence.activityLogId, log.id);
    expect(await db.activityDao.getActiveActivityLogOrNull(), isNull);

    inbox.add(
      _operation('duplicate', kind: 'activityOccurrences', payload: request),
    );
    expect(await receiver.receivePending(_scope, permitted: allowed), 0);
    expect(inbox.rejected, {'duplicate'});
    expect(await db.select(db.activityLog).get(), hasLength(1));
  });

  test('typed schedule activation keeps the published record ID', () async {
    await db.customStatement(
      "INSERT INTO activity(id,name,percentage_pre,percentage_post) VALUES(1,'Test',20,30)",
    );
    await db.customStatement(
      "INSERT INTO activity_schedule(id,activity_id,weekdays,start_minute,confirmation_mode,valid_from) "
      "VALUES(1,1,'1',1020,'before',1)",
    );
    final tomorrow = DateTime.now()
        .add(const Duration(days: 1))
        .millisecondsSinceEpoch;
    await db.customStatement(
      "INSERT INTO activity_occurrence(id,schedule_id,activity_id,started_at,action_at,confirmation_mode) VALUES(1,1,1,?,?,'before')",
      [tomorrow, tomorrow],
    );
    final store = TypedFamilyMirrorStore(db);
    final record = (await store.pending(
      _scope,
    )).singleWhere((change) => change.kind == 'activitySchedules');
    expect(await store.acknowledge(_scope, record), isTrue);
    final operation = _operation(
      'draft_schedule_edit',
      kind: 'activitySchedules',
      payload: {
        'edit': {
          'id': 1,
          'mirrorId': record.mirrorId ?? record.id,
          'changeToken': record.token,
        },
        'enabled': false,
        'effectiveFrom': 1,
      },
    );
    inbox.add(operation);
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    expect(inbox.bound[operation.operationId], 1);
    final schedule = await db.select(db.activitySchedule).getSingle();
    expect(schedule.enabled, isFalse);
    expect(schedule.id, 1);
    expect(await db.select(db.activityOccurrence).get(), isEmpty);
    expect(
      (await db
              .customSelect(
                'SELECT occurrence_id FROM family_plan_notification_cancellations WHERE cleared=0',
              )
              .getSingle())
          .read<int>('occurrence_id'),
      1,
    );
  });

  test(
    'activity edit keeps its published key and rejects stale tokens',
    () async {
      await db.customStatement(
        "INSERT INTO activity(name,percentage_pre,percentage_post) VALUES('Before',20,30)",
      );
      final store = TypedFamilyMirrorStore(db);
      final current = (await store.pending(
        _scope,
      )).singleWhere((change) => change.kind == 'activities');
      expect(await store.acknowledge(_scope, current), isTrue);
      Map<String, Object?> values(String name) => {
        'edit': {
          'id': 1,
          'mirrorId': current.mirrorId ?? current.id,
          'changeToken': current.token,
        },
        'activity': {'name': name, 'percentagePre': 20, 'percentagePost': 30},
      };
      const operationId = 'draft_activity_edit';
      inbox.add(
        _operation(operationId, kind: 'activities', payload: values('After')),
      );
      expect(await receiver.receivePending(_scope, permitted: allowed), 1);
      expect(inbox.bound[operationId], 1);
      final change = (await store.pending(
        _scope,
      )).singleWhere((change) => change.kind == 'activities');
      expect(change.mirrorId, current.mirrorId);
      inbox.add(
        _operation('stale-edit', kind: 'activities', payload: values('Stale')),
      );
      expect(await receiver.receivePending(_scope, permitted: allowed), 0);
      expect(inbox.rejected, {'stale-edit'});
      expect((await db.select(db.activity).getSingle()).name, 'After');
    },
  );

  test(
    'planned activity binds the Drift occurrence without starting it',
    () async {
      const mirrorId = 'draft_12345678901234567890';
      final start = DateTime.now().add(const Duration(hours: 2));
      inbox.add(
        _operation(
          mirrorId,
          kind: 'activityOccurrences',
          payload: {
            'activityId': null,
            'activity': {
              'name': 'Walk',
              'percentagePre': 90,
              'percentagePost': 95,
              'durationMinutes': 30,
            },
            'startedAt': start.millisecondsSinceEpoch,
            'durationMinutes': 30,
          },
        ),
      );
      expect(await receiver.receivePending(_scope, permitted: allowed), 1);
      final occurrence = await db.select(db.activityOccurrence).getSingle();
      expect(occurrence.status, 'planned');
      expect(occurrence.startedAt, start.millisecondsSinceEpoch);
      expect(inbox.bound[mirrorId], occurrence.id);
      final changes = await TypedFamilyMirrorStore(db).pending(_scope);
      expect(
        changes
            .singleWhere((change) => change.kind == 'activityOccurrences')
            .mirrorId,
        mirrorId,
      );
    },
  );

  test('retry binds one activity and its schedule to the same draft', () async {
    const mirrorId = 'draft_12345678901234567890';
    final start = DateTime.now().add(const Duration(days: 1));
    final values = {
      'activity': {
        'name': 'Walk',
        'percentagePre': 90,
        'percentagePost': 95,
        'durationMinutes': 30,
      },
      'schedule': {
        'weekdays': [start.weekday],
        'startMinute': 600,
        'durationMinutes': 30,
        'confirmationMode': 'automatic',
        'previousDayMinute': 1080,
        'validFrom': start.millisecondsSinceEpoch,
        'validUntil': null,
      },
    };
    inbox
      ..add(_operation(mirrorId, kind: 'activities', payload: values))
      ..failBind = true;
    await expectLater(
      receiver.receivePending(_scope, permitted: allowed),
      throwsA(isA<TestCaregiverBindFailure>()),
    );
    final first = await db.select(db.activity).getSingle();
    inbox.failBind = false;
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    expect(inbox.bound[mirrorId], first.id);
    expect((await db.select(db.activity).getSingle()).id, first.id);
    expect(
      (await db.select(db.activitySchedule).getSingle()).activityId,
      first.id,
    );
    final changes = await TypedFamilyMirrorStore(db).pending(_scope);
    expect(
      changes.singleWhere((change) => change.kind == 'activities').mirrorId,
      mirrorId,
    );

    const scheduleMirrorId = 'draft_09876543210987654321';
    inbox.add(
      _operation(
        scheduleMirrorId,
        kind: 'activitySchedules',
        payload: {'activityId': first.id, 'schedule': values['schedule']},
      ),
    );
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    final schedules = await db.select(db.activitySchedule).get();
    final added = schedules.singleWhere(
      (schedule) => schedule.id == inbox.bound[scheduleMirrorId],
    );
    expect(schedules, hasLength(2));
    expect(added.activityId, first.id);
    expect(
      (await TypedFamilyMirrorStore(db).pending(_scope)).any(
        (change) =>
            change.kind == 'activitySchedules' &&
            change.mirrorId == scheduleMirrorId,
      ),
      isTrue,
    );
  });

  test(
    'meal and inline ingredient are linked once after a failed bind',
    () async {
      const mirrorId = 'draft_12345678901234567890';
      inbox
        ..add(
          _operation(
            mirrorId,
            kind: 'meals',
            payload: {
              'name': 'Lunch',
              'category': 'lunch',
              'notes': '',
              'plannedAt': DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
              'ingredients': [
                {'ingredient': _ingredient, 'grams': 100},
              ],
            },
          ),
        )
        ..failBind = true;
      await expectLater(
        receiver.receivePending(_scope, permitted: allowed),
        throwsA(isA<TestCaregiverBindFailure>()),
      );
      inbox.failBind = false;
      expect(await receiver.receivePending(_scope, permitted: allowed), 1);
      final meal = await db.select(db.meal).getSingle();
      expect(meal.id, inbox.bound[mirrorId]);
      expect(meal.status, 'planned');
      expect(await _ingredientCount(db), 1);
      expect((await db.select(db.mealIngredients).getSingle()).mealId, meal.id);
      final changes = await TypedFamilyMirrorStore(db).pending(_scope);
      expect(
        changes.singleWhere((change) => change.kind == 'meals').mirrorId,
        mirrorId,
      );
      final store = TypedFamilyMirrorStore(db);
      final published = changes.singleWhere((change) => change.kind == 'meals');
      expect(await store.acknowledge(_scope, published), isTrue);
      final ingredient = await db.select(db.mealIngredients).getSingle();
      inbox.add(
        _operation(
          'meal-edit',
          kind: 'meals',
          payload: {
            'name': 'Renamed lunch',
            'category': 'lunch',
            'notes': '',
            'plannedAt': meal.plannedAt,
            'ingredients': [
              {'ingredientId': ingredient.ingredientId, 'grams': 125},
            ],
            'edit': {
              'id': meal.id,
              'mirrorId': mirrorId,
              'changeToken': published.token,
            },
          },
        ),
      );
      expect(await receiver.receivePending(_scope, permitted: allowed), 1);
      expect(inbox.bound['meal-edit'], meal.id);
      expect((await db.select(db.meal).getSingle()).name, 'Renamed lunch');
      expect(
        (await store.pending(
          _scope,
        )).singleWhere((change) => change.kind == 'meals').mirrorId,
        mirrorId,
      );
    },
  );

  test('applies an ingredient through Drift and binds its real ID', () async {
    inbox.add(_operation('op-1'));

    expect(await receiver.receivePending(_scope, permitted: allowed), 1);

    final id = inbox.bound['op-1']!;
    final saved = await db.ingredientDao.getIngredientById(id);
    expect(saved.name, 'Oat flakes');
    expect(saved.carbsPer100g, 60.0);
    final changes = await db
        .customSelect(
          "SELECT is_synced FROM typed_family_mirror_changes "
          "WHERE kind='ingredients' AND entity_id=?",
          variables: [Variable(id.toString())],
        )
        .get();
    expect(changes.single.read<int>('is_synced'), 0);
    expect(await receiver.receivePending(_scope, permitted: allowed), 0);
  });

  test('a failed bind is retried with the same ingredient', () async {
    inbox
      ..add(_operation('op-1'))
      ..failBind = true;
    await expectLater(
      receiver.receivePending(_scope, permitted: allowed),
      throwsA(isA<TestCaregiverBindFailure>()),
    );
    final count = await _ingredientCount(db);

    inbox.failBind = false;
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    expect(await _ingredientCount(db), count);
    final saved = await db.ingredientDao.getIngredientById(
      inbox.bound['op-1']!,
    );
    expect(saved.name, 'Oat flakes');
  });

  test('server authorization is required before any local write', () async {
    inbox
      ..add(_operation('revoked'))
      ..unauthorized.add('revoked');
    final before = await _ingredientCount(db);

    expect(await receiver.receivePending(_scope, permitted: allowed), 0);
    expect(await _ingredientCount(db), before);
    expect(inbox.bound, isEmpty);
  });

  test(
    'skips foreign scope, child-authored, bound and unknown kinds',
    () async {
      inbox
        ..add(_operation('old', consentRevision: 0))
        ..add(_operation('self', authorUid: 'child'))
        ..add(_operation('anonymous', authorUid: ''))
        ..add(_operation('done', id: 5))
        ..add(_operation('meal', kind: 'meal', payload: const {'name': 'x'}));
      final before = await _ingredientCount(db);

      expect(await receiver.receivePending(_scope, permitted: allowed), 0);
      expect(await _ingredientCount(db), before);
      expect(inbox.authorized, isEmpty);
    },
  );

  test(
    'invalid payloads are rejected durably and do not block others',
    () async {
      inbox
        ..add(_operation('extra', payload: {..._ingredient, 'mealId': 4}))
        ..add(_operation('macro', payload: {..._ingredient, 'fatPer100g': 120}))
        ..add(_operation('type', payload: {..._ingredient, 'name': 7}))
        ..add(_operation('ok'));

      expect(await receiver.receivePending(_scope, permitted: allowed), 1);
      expect(inbox.bound.keys, ['ok']);
      expect(inbox.rejected, {'extra', 'macro', 'type'});
      final rejected = await db
          .customSelect(
            'SELECT operation_id FROM typed_caregiver_operation_rejection '
            'ORDER BY operation_id',
          )
          .get();
      expect(rejected.map((row) => row.read<String>('operation_id')), [
        'extra',
        'macro',
        'type',
      ]);

      inbox.authorized.clear();
      expect(await receiver.receivePending(_scope, permitted: allowed), 0);
      expect(inbox.authorized, isEmpty);
    },
  );

  test(
    'a handler type error is retryable and does not block later drafts',
    () async {
      var attempts = 0;
      final receiver = TypedCaregiverOperationReceiver(
        db: db,
        inbox: inbox,
        handlers: {
          'ingredient': (_, operation) async {
            if (operation.operationId == 'next') return 42;
            attempts++;
            final Object invalid = 'unexpected write result';
            return invalid as int;
          },
        },
      );
      inbox
        ..add(_operation('retryable'))
        ..add(_operation('next'));
      for (var attempt = 1; attempt <= 2; attempt++) {
        await expectLater(
          receiver.receivePending(_scope, permitted: allowed),
          throwsA(isA<TypeError>()),
        );
        expect(attempts, attempt);
        expect(inbox.bound, {'next': 42});
      }
    },
  );

  test(
    'continues beyond 50 retryable failures and binds the 51st draft',
    () async {
      var handlerCalls = 0;
      final applied = <String>[];
      final receiver = TypedCaregiverOperationReceiver(
        db: db,
        inbox: inbox,
        handlers: {
          'ingredient': (_, operation) async {
            handlerCalls++;
            if (operation.operationId != 'op-50') {
              throw StateError('temporary failure ${operation.operationId}');
            }
            applied.add(operation.operationId);
            return 51;
          },
        },
      );
      for (var index = 0; index < 51; index++) {
        inbox.add(_operation('op-${index.toString().padLeft(2, '0')}'));
      }

      await expectLater(
        receiver.receivePending(_scope, permitted: allowed),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'temporary failure op-00',
          ),
        ),
      );

      expect(handlerCalls, 51);
      expect(applied, ['op-50']);
      expect(inbox.bound, {'op-50': 51});
      expect(inbox.rejected, isEmpty);
    },
  );

  test('durable rejections only block the matching collection', () async {
    var mealWrites = 0;
    final receiver = TypedCaregiverOperationReceiver(
      db: db,
      inbox: inbox,
      handlers: {
        'ingredient': (_, _) async => throw const FormatException('invalid'),
        'meals': (_, _) async => ++mealWrites,
      },
    );
    inbox.add(_operation('shared-id'));
    expect(await receiver.receivePending(_scope, permitted: allowed), 0);
    expect(inbox.rejected, {'shared-id'});

    inbox.rejected.clear();
    inbox.add(_operation('shared-id', kind: 'meals'));
    expect(await receiver.receivePending(_scope, permitted: allowed), 1);
    expect(mealWrites, 1);
  });

  test('a revoked permit stops before the local write', () async {
    inbox.add(_operation('op-1'));
    var calls = 0;
    final before = await _ingredientCount(db);

    expect(
      await receiver.receivePending(_scope, permitted: () async => ++calls < 3),
      0,
    );
    expect(await _ingredientCount(db), before);
  });

  test('disabled sharing aborts without writing or binding', () async {
    inbox.add(_operation('op-1'));
    await db.customStatement('UPDATE family_sync_identity SET enabled=0');
    final before = await _ingredientCount(db);

    await expectLater(
      receiver.receivePending(_scope, permitted: allowed),
      throwsStateError,
    );
    expect(await _ingredientCount(db), before);
    expect(inbox.bound, isEmpty);
  });

  test('Firestore documents are parsed strictly', () {
    expect(
      caregiverDomainOperationFromData('a', {
        'id': null,
        'authorUid': 'caregiver',
        'consentRevision': 1,
        'kind': 'ingredient',
        'payload': {'name': 'x'},
      })?.payload,
      {'name': 'x'},
    );
    for (final broken in <Map<String, dynamic>>[
      {'authorUid': 1, 'consentRevision': 1, 'kind': 'k', 'payload': {}},
      {'authorUid': 'c', 'consentRevision': '1', 'kind': 'k', 'payload': {}},
      {'authorUid': 'c', 'consentRevision': 1, 'kind': 'k', 'payload': []},
      {
        'id': 'x',
        'authorUid': 'c',
        'consentRevision': 1,
        'kind': 'k',
        'payload': {},
      },
    ]) {
      expect(caregiverDomainOperationFromData('a', broken), isNull);
    }
  });
}

Future<int> _ingredientCount(DatabaseImpl db) async =>
    (await db.customSelect('SELECT COUNT(*) AS c FROM ingredient').getSingle())
        .read<int>('c');
