import 'dart:io';

import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/common/family_sync/family_mirror_status.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_publisher.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/core/drift/family_sync/family_mirror_transport_mode.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late File file;
  late DatabaseImpl db;
  late TypedFamilyMirrorStore store;
  late TypedFamilyMirrorScope scope;

  Future<void> open() async {
    db = DatabaseImpl(NativeDatabase(file));
    store = TypedFamilyMirrorStore(db);
  }

  Future<void> setSharing(bool enabled) => db.customStatement(
    '''
    UPDATE family_sync_identity SET enabled=?, enabled_revision=enabled_revision+1
    WHERE singleton=1
    ''',
    [enabled ? 1 : 0],
  );

  Future<int> createMeal([String name = 'Lunch']) =>
      db.into(db.meal).insert(MealCompanion.insert(name: name));

  Future<TypedFamilyMirrorChange> mealChange(int id) async =>
      (await store.pending(scope)).singleWhere(
        (change) => change.kind == 'meals' && change.id == id.toString(),
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('typed_family_mirror_');
    file = File('${directory.path}/child.sqlite');
    await open();
    final source = await FamilyMirrorOutbox(db).bindOwner('child');
    await setSharing(true);
    scope = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: source,
      consentRevision: 1,
    );
  });

  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  test(
    'legacy lease is durable and executor alignment preserves local ownership',
    () async {
      final lease = await store.ensureActiveDeviceLease(scope);
      expect(lease, isNotNull);
      final adopted = (await store.readScope('child'))!;
      expect(adopted.deviceLease, lease);
      final first = await store.assignExecutor();
      expect(await store.alignExecutor(adopted, first, first + 10), first + 10);
      expect(await store.isExecutor(first), false);
      expect(await store.alignExecutor(adopted, first, first + 20), isNull);
      await db.close();
      await open();
      expect((await store.readScope('child'))!.deviceLease, lease);
      expect(await store.isExecutor(first + 10), true);
    },
  );

  test('typed activation stops legacy capture and seed after reopening', () async {
    final old = await createMeal('Original');
    Future<List<Map<String, Object?>>> legacy() async =>
        (await db
                .customSelect(
                  "SELECT * FROM family_sync_outbox WHERE kind='meals'",
                )
                .get())
            .map((row) => row.data)
            .toList();
    final savedLegacy = await legacy();
    expect(savedLegacy, hasLength(1));
    Future<bool> legacyTriggerInstalled() async =>
        (await db
            .customSelect(
              "SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='family_sync_meal_update'",
            )
            .getSingleOrNull()) !=
        null;
    expect(await legacyTriggerInstalled(), isTrue);
    expect(
      await store.activateTransport(scope, isCurrentAccount: () => true),
      isTrue,
    );
    await db.customStatement('UPDATE meal SET name=? WHERE id=?', [
      'Changed',
      old,
    ]);
    expect((await mealChange(old)).deleted, isFalse);
    await db.customStatement('DELETE FROM meal WHERE id=?', [old]);
    expect((await mealChange(old)).deleted, isTrue);
    final fresh = await createMeal('Only typed');
    expect((await mealChange(fresh)).deleted, isFalse);
    Future<bool> legacyTableInstalled() async =>
        (await db
            .customSelect(
              "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='family_sync_outbox'",
            )
            .getSingleOrNull()) !=
        null;
    expect(await legacyTableInstalled(), isFalse);
    expect(await legacyTriggerInstalled(), isFalse);
    await db.close();
    await open();
    expect(await legacyTableInstalled(), isFalse);
    expect(await legacyTriggerInstalled(), isFalse);
    expect((await mealChange(fresh)).deleted, isFalse);
  });

  test(
    'transport activation requires the currently enabled local scope',
    () async {
      expect(
        await store.activateTransport(scope, isCurrentAccount: () => false),
        isFalse,
      );
      await setSharing(false);
      await setSharing(true);
      expect(
        await store.activateTransport(scope, isCurrentAccount: () => true),
        isFalse,
      );
      expect(await usesTypedFamilyMirror(db), isFalse);
      final current = (await store.readScope('child'))!;
      expect(
        await store.activateTransport(current, isCurrentAccount: () => true),
        isTrue,
      );
      expect(await usesTypedFamilyMirror(db), isTrue);
    },
  );

  test(
    'a decision binding uses the confirmed token and stable draft path',
    () async {
      final id = await createMeal();
      const mirrorId = 'draft_12345678901234567890';
      await db.customStatement(
        '''
      INSERT INTO typed_family_mirror_document_key(owner_uid, source_id, kind, entity_id, mirror_id)
      VALUES (?, ?, 'meals', ?, ?)
      ''',
        [scope.ownerUid, scope.sourceId, '$id', mirrorId],
      );
      final sent = await mealChange(id);
      expect(await store.confirmedMealVersion(scope, id), isNull);
      expect(await store.acknowledge(scope, sent), isTrue);
      expect(await store.confirmedMealVersion(scope, id), (
        mirrorId: mirrorId,
        token: sent.token,
      ));
      await db.customStatement('UPDATE meal SET name=? WHERE id=?', [
        'Edited',
        id,
      ]);
      expect(await store.confirmedMealVersion(scope, id), isNull);
    },
  );

  test(
    'activity version is usable only while the exact change is acknowledged',
    () async {
      await db.customStatement(
        "INSERT INTO activity(id,name,percentage_pre,percentage_post) VALUES(1,'Walk',90,90)",
      );
      final activity = (await store.pending(scope)).singleWhere(
        (change) => change.kind == 'activities' && change.id == '1',
      );
      Future<({String mirrorId, String token})?> version() =>
          store.confirmedRecordVersion(scope, kind: 'activities', id: '1');
      expect(await version(), isNull);
      expect(await store.acknowledge(scope, activity), isTrue);
      expect(await version(), (mirrorId: '1', token: activity.token));
      await db.customStatement(
        "UPDATE activity SET name='Walk again' WHERE id=1",
      );
      expect(await version(), isNull);
    },
  );

  test('meal ingredients invalidate the confirmed parent version', () async {
    final id = await createMeal();
    await db.customStatement(
      "INSERT INTO ingredient(id,name,carbs_per_100g,fat_per_100g,fiber_per_100g,protein_per_100g,nutrition_confidence) "
      "VALUES(1001,'Test ingredient',1,1,1,1,1)",
    );
    final original = await mealChange(id);
    expect(await store.acknowledge(scope, original), isTrue);
    await db.customStatement(
      'INSERT INTO meal_ingredients(meal_id,ingredient_id,quantity_confidence) VALUES(?,1001,1)',
      [id],
    );
    expect(await store.confirmedMealVersion(scope, id), isNull);
    final afterInsert = await mealChange(id);
    expect(afterInsert.token, isNot(original.token));
    expect(await store.acknowledge(scope, afterInsert), isTrue);
    await db.customStatement(
      'UPDATE meal_ingredients SET amount=2 WHERE meal_id=?',
      [id],
    );
    expect(await store.confirmedMealVersion(scope, id), isNull);
    expect(await store.acknowledge(scope, await mealChange(id)), isTrue);
    await db.customStatement('DELETE FROM meal_ingredients WHERE meal_id=?', [
      id,
    ]);
    expect(await store.confirmedMealVersion(scope, id), isNull);
  });

  test(
    'pending closure survives restart and requires the matching generation',
    () async {
      await db.customStatement(
        'INSERT INTO family_mirror_transport_mode(singleton,typed) VALUES(1,1)',
      );
      await store.disableSharing('other');
      expect(await store.readScope('child'), isNotNull);
      await store.disableSharing('child');
      expect(await store.readScope('child'), isNull);
      final older = (await store.readScope('child', includeDisabled: true))!;
      expect(await store.hasPendingClosure('child'), isTrue);
      await db.close();
      await open();

      expect(await store.hasPendingClosure('child'), isTrue);
      expect(await store.hasPendingClosure('other'), isFalse);
      await setSharing(true);
      await store.disableSharing('child');
      await store.confirmClosure(older);
      expect(await store.hasPendingClosure('child'), isTrue);
      final current = (await store.readScope('child', includeDisabled: true))!;
      await store.confirmClosure(current);
      expect(await store.hasPendingClosure('child'), isFalse);
    },
  );

  test(
    'a different publication family requeues a previously exported meal',
    () async {
      final id = await createMeal();
      expect(await store.bindPublicationFamily(scope, 'family-one'), isTrue);
      scope = (await store.readScope('child'))!;
      final first = await mealChange(id);
      expect(await store.acknowledge(scope, first), isTrue);
      expect(await store.bindPublicationFamily(scope, 'family-one'), isTrue);
      expect(await store.pending(scope), isEmpty);

      await db.close();
      await open();
      final previousScope = (await store.readScope('child'))!;
      expect(await store.bindPublicationFamily(scope, 'family-two'), isTrue);
      expect(await store.pending(previousScope), isEmpty);
      expect(await store.acknowledge(previousScope, first), isFalse);
      scope = (await store.readScope('child'))!;
      final republished = await mealChange(id);
      expect(republished.token, isNot(first.token));
      expect(await store.acknowledge(previousScope, republished), isFalse);
      expect(await store.acknowledge(scope, republished), isTrue);
      expect(await store.isMealConfirmed(previousScope, id), isFalse);
      expect(await store.bindPublicationFamily(scope, 'family-two'), isTrue);
      expect(await store.pending(scope), isEmpty);
    },
  );

  test('setup rollback only closes the matching sharing generation', () async {
    expect(await store.matchesConsent(scope, enabled: true), isTrue);
    expect(await store.matchesConsent(scope, enabled: false), isFalse);
    expect(
      await store.activateTransport(scope, isCurrentAccount: () => true),
      isTrue,
    );
    await store.disableSharing(
      scope.ownerUid,
      expectedSource: scope.sourceId,
      expectedRevision: scope.consentRevision - 1,
    );
    expect(await store.readScope(scope.ownerUid), isNotNull);
    await store.disableSharing(
      scope.ownerUid,
      expectedSource: scope.sourceId,
      expectedRevision: scope.consentRevision,
    );
    expect(await store.readScope(scope.ownerUid), isNull);
    expect(await store.matchesConsent(scope, enabled: false), isFalse);
    final closed = (await store.readScope(
      scope.ownerUid,
      includeDisabled: true,
    ))!;
    expect(await store.matchesConsent(closed, enabled: false), isTrue);
    final closure = await db
        .customSelect(
          'SELECT consent_revision FROM typed_family_mirror_pending_closure',
        )
        .getSingle();
    expect(closure.read<int>('consent_revision'), scope.consentRevision + 1);
  });

  test(
    'a new executor invalidates the assignment on a separate connection',
    () async {
      final first = await store.assignExecutor();
      final oldScope = (await store.readScope(
        'child',
        executorAssignment: first,
      ))!;
      await createMeal();
      final sent = (await store.pending(oldScope)).single;
      expect(await store.isExecutor(first), isTrue);
      final otherDb = DatabaseImpl(NativeDatabase(file));
      addTearDown(otherDb.close);
      final other = TypedFamilyMirrorStore(otherDb);
      final next = await other.assignExecutor();
      expect(next, greaterThan(first));
      expect(await store.isExecutor(first), isFalse);
      expect(await store.isExecutor(next), isTrue);
      expect(await store.pending(oldScope), isEmpty);
      expect(await store.acknowledge(oldScope, sent), isFalse);
      final newScope = (await other.readScope(
        'child',
        executorAssignment: next,
      ))!;
      final current = (await other.pending(newScope)).single;
      expect(current.token, sent.token);
      expect(await other.acknowledge(newScope, current), isTrue);
    },
  );

  test(
    'another connection sees revocation while retaining its revision',
    () async {
      final otherDb = DatabaseImpl(NativeDatabase(file));
      addTearDown(otherDb.close);
      final other = TypedFamilyMirrorStore(otherDb);
      expect((await other.readScope('child'))?.consentRevision, 1);
      expect(await other.readScope('other', includeDisabled: true), isNull);

      await setSharing(false);
      expect(await other.readScope('child'), isNull);
      final revoked = await other.readScope('child', includeDisabled: true);
      expect(revoked?.sourceId, scope.sourceId);
      expect(revoked?.consentRevision, 2);
    },
  );

  test('typed installation also works without the legacy outbox table', () async {
    expect(
      await store.activateTransport(scope, isCurrentAccount: () => true),
      isTrue,
    );

    await db.close();
    await open();
    expect(
      await db
          .customSelect(
            "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='family_sync_outbox'",
          )
          .get(),
      isEmpty,
    );

    expect(
      await db
          .customSelect(
            "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='family_sync_caregiver_origin_migration'",
          )
          .get(),
      isEmpty,
    );
    final trigger = await db
        .customSelect(
          "SELECT name FROM sqlite_schema WHERE type='trigger' AND name='typed_family_mirror_meal_insert'",
        )
        .getSingle();
    expect(trigger.read<String>('name'), 'typed_family_mirror_meal_insert');
  });

  test(
    'a new token moves a frequently edited row behind existing work',
    () async {
      final first = await createMeal('First');
      final second = await createMeal('Second');
      final sent = (await store.pending(scope, limit: 1)).single;
      expect(sent.id, '$first');

      await db.customStatement('UPDATE meal SET notes=? WHERE id=?', [
        'Changed while sending',
        first,
      ]);
      expect(await store.acknowledge(scope, sent), isFalse);
      final queued = await store.pending(scope);
      expect(queued.map((change) => change.id), ['$second', '$first']);
      expect(queued.last.token, isNot(sent.token));
    },
  );

  test(
    'an obsolete kind never consumes a pending slot or accepts an ACK',
    () async {
      expect(
        await store.activateTransport(scope, isCurrentAccount: () => true),
        isTrue,
      );
      final id = await createMeal();
      await store.pending(scope);
      const obsolete = TypedFamilyMirrorChange(
        kind: 'aaaaObsolete',
        id: '1',
        token: 'old',
        payload: null,
      );
      await db.customStatement(
        '''
      INSERT INTO typed_family_mirror_changes (kind, entity_id, token, is_deleted)
      VALUES (?, ?, ?, 1)
      ''',
        [obsolete.kind, obsolete.id, obsolete.token],
      );

      final next = (await store.pending(scope, limit: 1)).single;
      expect(next.kind, 'meals');
      expect(next.id, id.toString());
      expect(await store.acknowledge(scope, obsolete), isFalse);
      expect(await store.acknowledge(scope, next), isTrue);
      expect(await store.pending(scope), isEmpty);
      expect(await readFamilyMirrorStatus(db), FamilyMirrorStatus.synchronized);
    },
  );

  test(
    'first snapshot ignores legacy flags and exact-token ACK is technical',
    () async {
      final id = await createMeal();
      await db.markMealsAsSynced(id);
      final legacyBefore = await FamilyMirrorOutbox(db).pending();
      await db.customStatement('UPDATE meal SET notes=? WHERE id=?', [
        'Keep the existing flag in shadow mode',
        id,
      ]);
      expect((await db.select(db.meal).getSingle()).isSynced, isTrue);

      final sent = await mealChange(id);
      expect(sent.payload?['name'], 'Lunch');
      final legacySent = (await FamilyMirrorOutbox(db).pending()).single;
      expect(sent.payload, legacySent.payload);
      expect(legacySent.revision, greaterThan(legacyBefore.single.revision));
      expect(await store.isMealConfirmed(scope, id), isFalse);
      expect(await store.acknowledge(scope, sent), isTrue);
      expect(await store.isMealConfirmed(scope, id), isTrue);
      expect(await store.acknowledge(scope, sent), isFalse);
      expect(await store.pending(scope), isEmpty);
      final row = await db.select(db.meal).getSingle();
      expect(row.isSynced, isTrue);
      expect(await db.select(db.mealStatusHistory).get(), isEmpty);
      final legacyAfter = await FamilyMirrorOutbox(db).pending();
      expect(legacyAfter.single.revision, legacySent.revision);
    },
  );

  test('first export matches every registered legacy projection', () async {
    for (final statement in [
      """INSERT INTO ingredient(id,name,carbs_per_100g,fat_per_100g,
        fiber_per_100g,protein_per_100g,nutrition_confidence)
        VALUES(1,'Bread',40,3,2,8,1)""",
      "INSERT INTO portion(id,name,unit_hint) VALUES(1,'Slice','slice')",
      """INSERT INTO ingredient_status_history(ingredient_id,carbs_per_100g,
        fat_per_100g,fiber_per_100g,protein_per_100g,nutrition_confidence)
        VALUES(1,42,3,2,8,1)""",
      """INSERT INTO ingredient_origin(ingredient_id,source,source_id)
        VALUES(1,'local','1')""",
      """INSERT INTO ingredient_portions(ingredient_id,portion_id,grams_per_portion)
        VALUES(1,1,30)""",
      """INSERT INTO quick_low_treatment_item(name,ingredient_id,portion_id,amount)
        VALUES('Bread',1,1,1)""",
      "INSERT INTO meal_template(id,name) VALUES(1,'Lunch template')",
      """INSERT INTO meal_template_ingredients(meal_template_id,ingredient_id,
        portion_id,quantity_confidence) VALUES(1,1,1,0.9)""",
      """INSERT INTO meal(id,name,status,planned_day,meal_template_id,
        add_on_bolus_context,treatment_surplus)
        VALUES(1,'Lunch','eating-extra','2026-11-25',1,
        '{"version":1,"originalStatus":"eating","awaitingBolus":true}',1),
        (2,'Dinner','planned',NULL,NULL,NULL,0)""",
      """INSERT INTO meal_ingredients(meal_id,ingredient_id,portion_id,quantity_confidence)
        VALUES(1,1,1,0.9)""",
      "INSERT INTO meal_status_history(meal_id,status) VALUES(1,'eating-extra')",
      "INSERT INTO meal(id,name,status) VALUES(3,'History','eaten-bolused')",
      "INSERT INTO meal_wizard_link(id,meal_id,remote_source,remote_wizard_id,relation_type) VALUES(1,3,'fixture','remote','initial')",
      "INSERT INTO meal_advisor_result(meal_id,result,initial_wait_time,final_wait_time,wait_time_ignored) VALUES(3,'manual',0,0,0)",
      "INSERT INTO stress_event(id,source,stress_level,occurred_at,recorded_at) VALUES(1,'fixture','low',1000,1000)",

      """INSERT INTO meal_snapshot(meal_id,snapshot_type,total_grams,total_carbs_g,
        total_fiber_g,total_net_carbs_g,total_fat_g,total_protein_g,total_calories_kcal)
        VALUES(1,'planned',30,12,1,11,1,2,67)""",
      """INSERT INTO activity(id,name,percentage_pre,percentage_post)
        VALUES(1,'Walk',90,90)""",
      """INSERT INTO activity_log(id,activity_id,started_at)
        VALUES(1,1,1000)""",
      """INSERT INTO activity_schedule(id,activity_id,weekdays,start_minute,
        confirmation_mode,valid_from) VALUES(1,1,'[1]',60,'automatic',1000)""",
      """INSERT INTO activity_occurrence(id,schedule_id,activity_id,started_at,
        action_at,confirmation_mode,activity_log_id)
        VALUES(1,1,1,1000,2000,'automatic',1)""",
      """INSERT INTO activity_occurrence_reschedule(occurrence_id,original_started_at)
        VALUES(1,2000)""",
      """INSERT INTO family_workflow_lock(kind,entity_id,phase,active,updated_at)
        VALUES('meal',1,'active',1,1000)""",
    ]) {
      await db.customStatement(statement);
    }
    final legacy = await FamilyMirrorOutbox(db).pending(limit: 100);
    final captures = await store.pending(scope, limit: 100);
    expect(captures.map((change) => change.kind).toSet(), {
      for (final integration in familyMirrorIntegrations) integration.kind,
    });
    expect(
      {
        for (final change in captures)
          if (!familyMirrorTypedOnlyKinds.contains(change.kind))
            (change.kind, change.id): change.payload,
      },
      {for (final record in legacy) (record.kind, record.id): record.payload},
    );
    expect(
      captures
          .singleWhere((change) => change.kind == 'mealWizardLinks')
          .payload?['remote_wizard_id'],
      'remote',
    );
    expect(
      captures
          .singleWhere((change) => change.kind == 'mealAdvisorResults')
          .payload?['result'],
      'manual',
    );
    expect(
      captures
          .singleWhere((change) => change.kind == 'stressEvents')
          .payload?['stress_level'],
      'low',
    );
    expect(
      legacy.where(
        (record) => familyMirrorTypedOnlyKinds.contains(record.kind),
      ),
      isEmpty,
    );
    for (final capture in captures) {
      expect(await store.acknowledge(scope, capture), isTrue);
    }
    expect(await store.pending(scope), isEmpty);
    final legacyAfter = await FamilyMirrorOutbox(db).pending(limit: 100);
    expect(
      legacyAfter.map((record) => (record.kind, record.id, record.revision)),
      legacy.map((record) => (record.kind, record.id, record.revision)),
    );
  });

  test('foreground A to B to A keeps the last token dirty', () async {
    final id = await createMeal();
    final sent = await mealChange(id);
    final warned = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    // UI and foreground intentionally use separate executors on this file.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final foreground = DatabaseImpl(NativeDatabase(file));
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = warned;
    try {
      await foreground.customStatement('UPDATE meal SET name=? WHERE id=?', [
        'Dinner',
        id,
      ]);
      final middle = await mealChange(id);
      expect(middle.token, isNot(sent.token));
      await foreground.customStatement('UPDATE meal SET name=? WHERE id=?', [
        'Lunch',
        id,
      ]);
      final latest = await mealChange(id);
      expect(latest.token, isNot(anyOf(sent.token, middle.token)));
      expect(latest.payload, sent.payload);
      expect(await store.acknowledge(scope, sent), isFalse);
      expect(await store.acknowledge(scope, middle), isFalse);
      expect((await mealChange(id)).token, latest.token);
    } finally {
      await foreground.close();
    }
  });

  test(
    'history, snapshot, rollback, cascading deletion and SET NULL',
    () async {
      final id = await createMeal();
      final copy = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Copy', basedOnMealId: Value(id)));
      for (final change in await store.pending(scope)) {
        expect(await store.acknowledge(scope, change), isTrue);
      }

      await expectLater(
        db.transaction(() async {
          await db.mealDao.updateMealStatus(id, 'eating');
          throw StateError('Rollback');
        }),
        throwsStateError,
      );
      expect(await store.pending(scope), isEmpty);
      expect(await db.select(db.mealStatusHistory).get(), isEmpty);

      await db.mealDao.updateMealStatus(id, 'eating');
      final snapshot = await db
          .into(db.mealSnapshot)
          .insert(
            MealSnapshotCompanion.insert(
              mealId: id,
              snapshotType: 'planned',
              totalGrams: 150,
              totalCarbsG: 42,
              totalFiberG: 0.6,
              totalNetCarbsG: 41.4,
              totalFatG: 0.45,
              totalProteinG: 4.05,
              totalCaloriesKcal: 188,
            ),
          );
      final before = await store.pending(scope);
      expect(
        before.map((change) => change.kind),
        unorderedEquals(['mealHistory', 'mealSnapshots', 'meals']),
      );
      expect(
        before
            .singleWhere((change) => change.kind == 'mealHistory')
            .payload?['status'],
        'eating',
      );
      expect(
        before.singleWhere((change) => change.kind == 'mealSnapshots').id,
        snapshot.toString(),
      );

      await db.deleteMealById(id);
      final after = await store.pending(scope);
      expect(
        after.where((change) => change.deleted).map((change) => change.kind),
        unorderedEquals(['mealHistory', 'mealSnapshots', 'meals']),
      );
      final kept = after.singleWhere((change) => !change.deleted);
      expect(kept.id, copy.toString());
      expect(kept.payload?['based_on_meal_id'], isNull);
      for (final change in before) {
        expect(await store.acknowledge(scope, change), isFalse);
      }
    },
  );

  for (final enabled in [true, false]) {
    test('cascades and SET NULL with publication enabled=$enabled', () async {
      final meal = await createMeal();
      final copy = await db
          .into(db.meal)
          .insert(
            MealCompanion.insert(name: 'Kept meal', basedOnMealId: Value(meal)),
          );
      final ingredient = await db
          .into(db.ingredient)
          .insert(
            IngredientCompanion.insert(
              name: 'Rice',
              carbsPer100g: 30,
              fatPer100g: 1,
              fiberPer100g: 1,
              proteinPer100g: 2,
              nutritionConfidence: 1,
            ),
          );
      final link = await db
          .into(db.mealIngredients)
          .insert(
            MealIngredientsCompanion.insert(
              mealId: meal,
              ingredientId: ingredient,
              quantityConfidence: 1,
            ),
          );
      await db.mealDao.updateMealStatus(meal, 'eating');
      final history = (await db.select(db.mealStatusHistory).getSingle()).id;
      final snapshot = await db
          .into(db.mealSnapshot)
          .insert(
            MealSnapshotCompanion.insert(
              mealId: meal,
              snapshotType: 'planned',
              totalGrams: 100,
              totalCarbsG: 30,
              totalFiberG: 1,
              totalNetCarbsG: 29,
              totalFatG: 1,
              totalProteinG: 2,
              totalCaloriesKcal: 137,
            ),
          );
      for (final sql in [
        "INSERT INTO activity(id,name,percentage_pre,percentage_post) VALUES(1,'Walk',90,90)",
        "INSERT INTO activity_log(id,activity_id,started_at) VALUES(1,1,1000)",
        "INSERT INTO activity_schedule(id,activity_id,weekdays,start_minute,confirmation_mode,valid_from) "
            "VALUES(1,1,'[1]',60,'automatic',1000)",
        "INSERT INTO activity_occurrence(id,schedule_id,activity_id,started_at,action_at,confirmation_mode,activity_log_id) "
            "VALUES(1,1,1,1000,2000,'automatic',1)",
        'INSERT INTO activity_occurrence_reschedule(occurrence_id,original_started_at) VALUES(1,2000)',
      ]) {
        await db.customStatement(sql);
      }
      final remote = <(String, String), Map<String, dynamic>>{};
      TypedFamilyMirrorPublisher publisher() => TypedFamilyMirrorPublisher(
        store: store,
        publish: (_, change, {required permitted}) async {
          expect(await permitted(), isTrue);
          final key = (change.kind, change.id);
          if (change.deleted) {
            remote.remove(key);
          } else {
            remote[key] = change.payload!;
          }
        },
      );
      await publisher().flush(scope);
      final removed = {
        ('meals', '$meal'),
        ('mealIngredients', '$link'),
        ('mealHistory', '$history'),
        ('mealSnapshots', '$snapshot'),
        ('activities', '1'),
        ('activitySchedules', '1'),
        ('activityOccurrences', '1'),
        ('activityOccurrenceReschedules', '1'),
        ('activityLogs', '1'),
      };
      expect(remote.keys, containsAll(removed));

      if (!enabled) await setSharing(false);
      await expectLater(
        db.customStatement('DELETE FROM ingredient WHERE id=?', [ingredient]),
        throwsA(isA<SqliteException>()),
      );
      final restrict = await db
          .customSelect(
            'SELECT is_deleted, is_synced FROM typed_family_mirror_changes '
            "WHERE kind='ingredients' AND entity_id='$ingredient'",
          )
          .getSingle();
      expect(restrict.data, {'is_deleted': 0, 'is_synced': 1});
      await db.deleteMealById(meal);
      await db.customStatement('DELETE FROM activity WHERE id=1');
      final flags = await db
          .customSelect(
            'SELECT kind, entity_id, is_deleted, is_synced '
            'FROM typed_family_mirror_changes WHERE is_synced=0',
          )
          .get();
      expect(
        {
          for (final row in flags)
            (row.read<String>('kind'), row.read<String>('entity_id')): row
                .read<int>('is_deleted'),
        },
        {for (final key in removed) key: 1, ('meals', '$copy'): 0},
      );
      expect((await db.mealDao.getMealById(copy))?.basedOnMealId, isNull);
      if (!enabled) {
        await publisher().flush(scope);
        expect(remote.keys, containsAll(removed));
        await db.close();
        await open();
        await setSharing(true);
        scope = TypedFamilyMirrorScope(
          ownerUid: scope.ownerUid,
          sourceId: scope.sourceId,
          consentRevision: 3,
        );
      }
      await publisher().flush(scope);
      expect(remote.keys.toSet().intersection(removed), isEmpty);
      expect(remote[('meals', '$copy')]?['based_on_meal_id'], isNull);
      expect(remote[('ingredients', '$ingredient')]?['name'], 'Rice');
      final tombstones = await db
          .customSelect(
            'SELECT is_synced FROM typed_family_mirror_changes WHERE is_deleted=1',
          )
          .get();
      expect(tombstones, hasLength(removed.length));
      expect(
        tombstones.map((row) => row.read<int>('is_synced')),
        everyElement(1),
      );
    });
  }

  test(
    'disabled deletion survives restart and stale consent cannot ACK',
    () async {
      final id = await createMeal();
      const mirrorId = 'draft_12345678901234567890';
      await db.customStatement(
        '''
        INSERT INTO typed_family_mirror_document_key
          (owner_uid, source_id, kind, entity_id, mirror_id)
        VALUES (?, ?, 'meals', ?, ?)
        ''',
        [scope.ownerUid, scope.sourceId, '$id', mirrorId],
      );
      final sent = await mealChange(id);
      expect(sent.mirrorId, mirrorId);
      expect(await store.acknowledge(scope, sent), isTrue);
      final oldScope = scope;
      await setSharing(false);
      await db.deleteMealById(id);
      expect(await store.pending(scope), isEmpty);
      await db.close();

      await open();
      await setSharing(true);
      scope = TypedFamilyMirrorScope(
        ownerUid: oldScope.ownerUid,
        sourceId: oldScope.sourceId,
        consentRevision: 3,
      );
      final tombstone = await mealChange(id);
      expect(tombstone.deleted, isTrue);
      expect(tombstone.mirrorId, mirrorId);
      expect(await store.acknowledge(oldScope, tombstone), isFalse);
      expect(await store.acknowledge(scope, sent), isFalse);

      await db
          .into(db.meal)
          .insert(MealCompanion.insert(id: Value(id), name: 'Dinner'));
      final replacement = await mealChange(id);
      expect(replacement.deleted, isFalse);
      expect(await store.acknowledge(scope, tombstone), isFalse);
      expect(await store.acknowledge(scope, replacement), isTrue);
    },
  );
}
