import 'package:clock/clock.dart';
import 'package:diabeatthis/common/meal/meal_activation_guard.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_progress.dart';
import 'package:diabeatthis/common/meal/meal_extended_carbs.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/complete_meal_use_case.dart';
import 'package:diabeatthis/features/meals/data/domain/use_cases/continue_meal_without_bolus_link.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/finalize_meal_summary_use_case.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/record_meal_add_on_use_case.dart';
import 'package:diabeatthis/features/meal_summary/domain/utils/meal_completion_amounts.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../foreground/utils/fake_notifications_controller.dart';
import '../../../../helpers/delivered_meal_bolus.dart';
import 'record_meal_add_on_use_case_test.dart' show seedAddOnMeal, addOnDraft;

void main() {
  final start = DateTime(2026, 11, 2, 12);

  Future<(DatabaseImpl, ProviderContainer)> setUpMeal(String status) async {
    final db = DatabaseImpl(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationsControllerUiProvider.overrideWithValue(
          FakeNotificationsController(),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await seedAddOnMeal(db, start, status: status);
    // The calculator entry covers all 42 g of the planned carbohydrates.
    final wizardAt = start.add(const Duration(seconds: 10));
    await db.customStatement(
      "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
      [wizardAt.millisecondsSinceEpoch],
    );
    await seedDeliveredMealBolus(db, wizardAt);
    await db.mealWizardLinkDao.link(
      mealId: 1,
      localWizardId: 'init',
      relationType: 'initial',
    );
    return (db, container);
  }

  Future<MealCompletionResult> complete(
    ProviderContainer container,
    DatabaseImpl db,
    DateTime end,
  ) async {
    final draft = await addOnDraft(db);
    return withClock(
      Clock.fixed(end),
      () => container
          .read(completeMealUseCaseProvider)
          .call(
            draft: draft,
            choice: inferMealCompletionChoice(draft),
            endedAt: end,
          ),
    );
  }

  test(
    'food-first meal with carbs covered keeps the deferred eCarbs as a pending request',
    () async {
      final (db, container) = await setUpMeal('eating-then-bolus');
      final end = start.add(const Duration(minutes: 20));
      final result = await complete(container, db, end);
      final expected = mealExtendedCarbsFromMacros(
        await db.ingredientDao.totalsForMealConsumed(1),
      );
      expect(expected, greaterThan(0));
      expect(result.requiresBolus, isTrue);
      expect(result.aapsCarbs?.carbs, 0);
      expect(result.aapsCarbs?.extendedCarbs, expected);
      expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');
      final context = (await readMealAddOnBolusContext(db, 1))!;
      expect(context.awaitingBolus, isFalse);
      expect(context.requestedCarbs, 0);
      expect(context.requestedExtendedCarbs, expected);
      expect(context.extendedCarbsConfirmed, isFalse);
    },
  );

  test(
    'unentered add-on eCarbs are carried into the completion request',
    () async {
      final (db, container) = await setUpMeal('bolused-eating');
      final addOnAt = start.add(const Duration(minutes: 10));
      final added = await withClock(
        Clock.fixed(addOnAt),
        () async => container
            .read(recordMealAddOnUseCaseProvider)
            .call(await addOnDraft(db, meat: 200)),
      );
      expect(added.aapsCarbs.extendedCarbs, greaterThan(0));

      final result = await complete(
        container,
        db,
        addOnAt.add(const Duration(minutes: 5)),
      );
      expect(result.requiresBolus, isTrue);
      expect(result.aapsCarbs?.extendedCarbs, added.aapsCarbs.extendedCarbs);
      final context = (await readMealAddOnBolusContext(db, 1))!;
      expect(context.requestedExtendedCarbs, added.aapsCarbs.extendedCarbs);
      expect(context.extendedCarbsConfirmed, isFalse);
    },
  );

  test(
    'a meal waiting only for eCarbs blocks the next meal until its process ends',
    () async {
      final (db, container) = await setUpMeal('eating-then-bolus');
      final end = start.add(const Duration(minutes: 20));
      await complete(container, db, end);
      await db.customStatement(
        "INSERT INTO meal (id,name,planned_at,status) VALUES (2,'Snack',?,'planned')",
        [end.millisecondsSinceEpoch],
      );
      await expectLater(
        db.transaction(
          () => ensureMealActivationAllowed(
            db,
            2,
            allowedStatuses: const {'planned'},
          ),
        ),
        throwsA(isA<MealActivationException>()),
      );
      expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');
    },
  );

  test(
    'a meal still waiting for its carbs bolus keeps blocking the next meal',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          notificationsControllerUiProvider.overrideWithValue(
            FakeNotificationsController(),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await seedAddOnMeal(db, start);
      final end = start.add(const Duration(minutes: 20));
      final result = await complete(container, db, end);
      expect(result.aapsCarbs?.carbs, greaterThan(0));
      await db.customStatement(
        "INSERT INTO meal (id,name,planned_at,status) VALUES (2,'Snack',?,'planned')",
        [end.millisecondsSinceEpoch],
      );
      await expectLater(
        db.transaction(
          () => ensureMealActivationAllowed(
            db,
            2,
            allowedStatuses: const {'planned'},
          ),
        ),
        throwsA(isA<MealActivationException>()),
      );
      expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');
    },
  );

  test(
    'explicitly skipping the pending eCarbs finishes the meal and records the skipped grams',
    () async {
      final (db, container) = await setUpMeal('eating-then-bolus');
      final end = start.add(const Duration(minutes: 20));
      final result = await complete(container, db, end);
      final requested = result.aapsCarbs!.extendedCarbs;

      final skipped = await withClock(
        Clock.fixed(end.add(const Duration(minutes: 5))),
        () => db.mealDao.skipPendingExtendedCarbs(1),
      );

      expect(skipped, isTrue);
      final meal = (await db.mealDao.getMealById(1))!;
      expect(meal.status, 'summarized');
      expect(meal.skippedExtendedCarbs, requested);
      await db.customStatement(
        "INSERT INTO meal (id,name,planned_at,status) VALUES (2,'Snack',?,'planned')",
        [end.millisecondsSinceEpoch],
      );
      await db.transaction(
        () => ensureMealActivationAllowed(
          db,
          2,
          allowedStatuses: const {'planned'},
        ),
      );
    },
  );

  test('skipping is refused while the carbs bolus is still pending', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationsControllerUiProvider.overrideWithValue(
          FakeNotificationsController(),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await seedAddOnMeal(db, start);
    await complete(container, db, start.add(const Duration(minutes: 20)));

    expect(await db.mealDao.skipPendingExtendedCarbs(1), isFalse);
    final meal = (await db.mealDao.getMealById(1))!;
    expect(meal.status, 'waiting-for-bolus');
    expect(meal.skippedExtendedCarbs, isNull);
  });

  test(
    'continuing without a bolus link cannot silently drop the pending eCarbs',
    () async {
      final (db, container) = await setUpMeal('eating-then-bolus');
      await complete(container, db, start.add(const Duration(minutes: 20)));

      expect(await continueMealWithoutBolusLink(db, 1), isFalse);
      final meal = (await db.mealDao.getMealById(1))!;
      expect(meal.status, 'waiting-for-bolus');
      expect(meal.skippedExtendedCarbs, isNull);
    },
  );

  test(
    'eating less after an unentered add-on asks only for the eCarbs still owed',
    () async {
      final (db, container) = await setUpMeal('bolused-eating');
      final addOnAt = start.add(const Duration(minutes: 10));
      final before = mealExtendedCarbsFromMacros(
        await db.ingredientDao.totalsForMealConsumed(1),
      );
      final added = await withClock(
        Clock.fixed(addOnAt),
        () async => container
            .read(recordMealAddOnUseCaseProvider)
            .call(await addOnDraft(db, meat: 200)),
      );
      expect(added.aapsCarbs.extendedCarbs, greaterThan(0));

      // Only part of the extra meat was eaten.
      final end = addOnAt.add(const Duration(minutes: 5));
      final draft = await addOnDraft(db, meat: 150);
      final result = await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final consumed = mealExtendedCarbsFromMacros(
        await db.ingredientDao.totalsForMealConsumed(1),
      );
      expect(consumed, lessThan(before + added.aapsCarbs.extendedCarbs));
      expect(result.aapsCarbs?.extendedCarbs, consumed - before);
    },
  );

  test(
    'finalizing an eaten food-first meal also keeps the deferred eCarbs pending',
    () async {
      final (db, container) = await setUpMeal('eating-then-bolus');
      final end = start.add(const Duration(minutes: 20));
      await db.mealDao.updateMealStatus(1, 'eaten', occurredAt: end);
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end.add(const Duration(minutes: 1))),
        () => container.read(finalizeMealSummaryUseCaseProvider).call(draft),
      );
      final expected = mealExtendedCarbsFromMacros(
        await db.ingredientDao.totalsForMealConsumed(1),
      );
      expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');
      final context = (await readMealAddOnBolusContext(db, 1))!;
      expect(context.awaitingBolus, isFalse);
      expect(context.requestedCarbs, 0);
      expect(context.requestedExtendedCarbs, expected);
    },
  );


  test('skipping eCarbs again after an add-on keeps the total skipped grams', () async {
    final (db, container) = await setUpMeal('eating-then-bolus');
    final end = start.add(const Duration(minutes: 20));
    final first = (await complete(container, db, end)).aapsCarbs!.extendedCarbs;
    expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);

    // Reopened for an add-on whose carbs were covered, then finished again
    // without the add-on eCarbs.
    final addOnAt = end.add(const Duration(minutes: 10));
    await db.mealDao.updateMealStatus(1, 'eating-extra', occurredAt: addOnAt);
    await db.mealDao.updateMealStatus(
      1,
      'waiting-for-bolus',
      occurredAt: addOnAt.add(const Duration(minutes: 5)),
    );
    await (db.update(db.meal)..where((row) => row.id.equals(1))).write(
      MealCompanion(
        addOnBolusContext: Value(
          MealAddOnBolusContext(
            originalStatus: 'eating-extra',
            eatingStartedAt: addOnAt,
            requestedAt: addOnAt,
            coveredCarbs: 42,
            statusCoveredCarbs: 42,
            reportedExtendedCarbs: first + 5,
            requestedCarbs: 0,
            requestedExtendedCarbs: 5,
            awaitingBolus: false,
            bolusConfirmed: true,
          ).encode(),
        ),
      ),
    );

    expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
    expect((await db.mealDao.getMealById(1))!.skippedExtendedCarbs, first + 5);
  });
}
