import 'package:clock/clock.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_edit_lock.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_mirror_provider.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

void main() {
  test(
    'fresh Drift tables and SQL journals have physical sync flags',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final missing = await db
          .customSelect(
            "SELECT name FROM sqlite_schema WHERE type = 'table' "
            "AND name NOT GLOB 'sqlite_*' AND (SELECT count(*) "
            "FROM pragma_table_info(sqlite_schema.name) "
            "WHERE name IN ('is_synced', 'is_deleted') AND \"notnull\" = 1 "
            "AND dflt_value = '0') != 2",
          )
          .get();
      expect(missing.map((row) => row.read<String>('name')), isEmpty);
    },
  );

  test(
    'an unconfirmed meal bypasses the remote request and edit lock',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final meal = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'A'));
      final lock = MealDecisionEditLock(db);
      await expectLater(
        lock.create(
          meal,
          'local-request',
          () async => throw StateError('Unexpected remote request'),
          isMealConfirmed: () async => false,
        ),
        throwsA(isA<MealDecisionRequiresSyncedMeal>()),
      );
      expect(
        await db.mealDao.writeMeal(meal, const MealCompanion(name: Value('B'))),
        1,
      );
    },
  );

  test(
    'a decision requires the confirmed meal in the current consent scope',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final source = await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
      );
      final id = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
      final store = TypedFamilyMirrorStore(db);
      final unboundScope = (await store.readScope('child'))!;
      expect(await store.bindPublicationFamily(unboundScope, 'family'), isTrue);
      final scope = (await store.readScope('child'))!;
      Future<bool> confirmed() => isDecisionMealConfirmed(
        db,
        ownerUid: 'child',
        sourceId: source,
        mealId: id,
      );

      final change = (await store.pending(scope)).single;
      expect(await confirmed(), isFalse);
      expect(await store.acknowledge(scope, change), isTrue);
      expect(await confirmed(), isTrue);
      final prior = await store.confirmedMealVersion(scope, id);
      final postponedAt = clock
          .now()
          .add(const Duration(minutes: 15))
          .millisecondsSinceEpoch;
      expect(await db.mealDao.applyCaregiverMealDeferral(id, postponedAt), 1);
      expect(await confirmed(), isFalse);
      final postponed = (await store.pending(scope)).single;
      expect(postponed.token, isNot(prior?.token));
      expect((await db.mealDao.getMealById(id))?.plannedAt, postponedAt);
      expect(await store.acknowledge(scope, postponed), isTrue);
      final confirmedPostponement = await store.confirmedMealVersion(scope, id);
      expect(confirmedPostponement?.mirrorId, prior?.mirrorId);
      expect(confirmedPostponement?.token, postponed.token);
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled_revision=2',
      );
      expect(await confirmed(), isFalse);
    },
  );

  test('pending request blocks writes and deletion for its meal', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final meal = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
    final other = await db
        .into(db.meal)
        .insert(MealCompanion.insert(name: 'B'));
    final lock = MealDecisionEditLock(db);
    const change = MealCompanion(name: Value('Edited'));
    await lock.create(meal, 'local-request', () async {
      await expectLater(db.mealDao.writeMeal(meal, change), throwsStateError);
      return {
        'requestId': 'server-request',
        'status': 'open',
        'deadline': clock
            .now()
            .add(const Duration(minutes: 5))
            .millisecondsSinceEpoch,
      };
    });

    await expectLater(db.deleteMeal(meal), throwsStateError);
    expect(await db.mealDao.writeMeal(other, change), 1);
    final newTime = clock.now().add(const Duration(minutes: 10));
    expect(
      await db.mealDao.applyCaregiverMealDeferral(
        meal,
        newTime.millisecondsSinceEpoch,
      ),
      1,
    );

    await lock.observe(meal, {'id': 'server-request', 'status': 'accepted'});
    expect(await db.mealDao.writeMeal(meal, change), 1);
    await db.deleteMeal(meal);
  });

  test(
    'a decision protects planned ingredients but allows later consumption',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final meal = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'A'));
      await db.customStatement('''
      INSERT INTO ingredient(id, name, carbs_per_100g, fat_per_100g,
        fiber_per_100g, protein_per_100g, nutrition_confidence)
      VALUES (1, 'Test', 50, 0, 5, 0, 1)
      ''');
      final entry = MealIngredientsCompanion.insert(
        mealId: meal,
        ingredientId: 1,
        quantityConfidence: 1,
        gramsPerPortionUsed: const Value(1),
      );
      final id = await db.mealIngredientsDao.add(entry);
      final lock = MealDecisionEditLock(db);
      await lock.observe(meal, {
        'id': 'request',
        'status': 'waiting',
        'deadline': clock
            .now()
            .add(const Duration(minutes: 2))
            .millisecondsSinceEpoch,
      });
      final blocked = throwsA(
        isA<SqliteException>().having(
          (error) => error.message,
          'message',
          contains('awaiting a caregiver decision'),
        ),
      );
      await expectLater(db.mealIngredientsDao.add(entry), blocked);
      await expectLater(
        db.customStatement('UPDATE meal_ingredients SET amount=1 WHERE id=?', [
          id,
        ]),
        blocked,
      );
      await expectLater(
        db.customStatement('DELETE FROM meal_ingredients WHERE id=?', [id]),
        blocked,
      );
      await db.customStatement(
        'UPDATE meal_ingredients SET is_synced=1 WHERE id=?',
        [id],
      );
      await db.customStatement("UPDATE meal SET status='eating' WHERE id=?", [
        meal,
      ]);
      await db.mealIngredientsDao.updateMealIngredientConsumed(id, 1, 1);
      expect(
        (await db.mealIngredientsDao.getMealIngredientsForMeal(
          meal,
        )).single.consumedAmount,
        1,
      );
    },
  );

  test('a request that times out releases the edit lock locally', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final meal = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
    final lock = MealDecisionEditLock(db);
    final deadline = DateTime(2025, 1, 1, 12);
    await lock.observe(meal, {
      'id': 'request',
      'status': 'waiting',
      'deadline': deadline.millisecondsSinceEpoch,
    });

    await withClock(
      Clock.fixed(deadline.subtract(const Duration(seconds: 1))),
      () async {
        await expectLater(db.deleteMeal(meal), throwsStateError);
      },
    );
    await withClock(Clock.fixed(deadline), () => db.deleteMeal(meal));
  });

  test(
    'an interrupted acceptance cannot hold the edit lock indefinitely',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final meal = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'A'));
      final lock = MealDecisionEditLock(db);
      final deadline = DateTime(2025, 1, 1, 12);
      await lock.observe(meal, {
        'id': 'request',
        'status': 'accepting',
        'deadline': deadline.millisecondsSinceEpoch,
      });
      await withClock(Clock.fixed(deadline), () async {
        expect(await lock.hasPendingRequest(meal), isTrue);
      });
      await withClock(
        Clock.fixed(deadline.add(mealDecisionAcceptanceGrace)),
        () async {
          expect(await lock.hasPendingRequest(meal), isFalse);
          await db.deleteMeal(meal);
        },
      );
    },
  );

  test('definitive rejection releases only a fresh reservation', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final meal = await db.into(db.meal).insert(MealCompanion.insert(name: 'A'));
    final lock = MealDecisionEditLock(db);
    Future<Map<String, dynamic>> reject() async =>
        throw const MealDecisionCreationRejected('Denied');
    final rejected = throwsA(isA<MealDecisionCreationRejected>());

    await expectLater(lock.create(meal, 'initial', reject), rejected);
    expect(await lock.hasPendingRequest(meal), isFalse);
    await expectLater(
      lock.create(meal, 'ambiguous', () async => throw StateError('Offline')),
      throwsStateError,
    );
    await expectLater(
      lock.create(
        meal,
        'ambiguous',
        () async => throw StateError('Unexpected retry write'),
        reconcile: reject,
      ),
      rejected,
    );
    expect(await lock.hasPendingRequest(meal), isTrue);
  });
}
