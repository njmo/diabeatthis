import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:diabeatthis/core/data_sources/local_mirror/mappers/bolus_wizard_drift_mapper.dart';
import 'package:diabeatthis/core/domain/model/bolus_wizard.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' hide BolusWizard;
import 'package:diabeatthis/features/dashboard/data/repositories/meal_advisor_result_store.dart';
import 'package:diabeatthis/features/dashboard/data/use_cases/meal_advisor_result_use_case.dart';
import 'package:diabeatthis/features/dashboard/data/utils/meal_advisor.dart';
import 'package:diabeatthis/features/meals/data/domain/use_cases/link_calculator_entry_and_continue.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../foreground/tasks/meal_monitor_test.dart'
    show testBolusCalculatorResult;

BolusWizard _wizard(String id, {double insulin = 2}) => BolusWizard(
  nightscoutObjectId: null,
  localId: id,
  createdAt: DateTime(2026, 12, 7, 12),
  date: DateTime(2026, 12, 7, 12),
  glucose: 120,
  units: 'mg/dl',
  notes: null,
  calculatorResult: testBolusCalculatorResult(carbs: 40, totalInsulin: insulin),
);

void main() {
  late DatabaseImpl db;

  Future<int> waitingMeal({
    String? context,
    MealDecision decision = MealDecision.bolusAndEatNow,
  }) async {
    final id = await db
        .into(db.meal)
        .insert(
          MealCompanion.insert(
            name: 'Lunch',
            status: const Value('waiting-for-bolus'),
            addOnBolusContext: Value(context),
          ),
        );
    await MealAdvisorResultUseCase(
      DriftMealAdvisorResultStore(dao: db.mealAdvisorResultDao),
    ).saveMealAdvice(id, MealAdvice.full(decision, null, DateTime.now()));
    return id;
  }

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    await db
        .into(db.bolusWizard)
        .insert(_wizard('w1').toCompanion(TreatmentsSource.aaps));
  });
  tearDown(() => db.close());

  test('links the chosen entry and continues the meal together', () async {
    final id = await waitingMeal();

    expect(
      await linkCalculatorEntryAndContinue(db, id, _wizard('w1')),
      MealCalculatorEntryLinkResult.linked,
    );

    expect((await db.mealDao.getMealById(id))?.status, 'bolused-eating');
    final links = await db.mealWizardLinkDao.forMeal(id);
    expect(links.single.localWizardId, 'w1');
    expect(links.single.dismissed, isFalse);
  });

  test('an entry linked to another meal is not taken over', () async {
    final other = await waitingMeal();
    await linkCalculatorEntryAndContinue(db, other, _wizard('w1'));
    final id = await waitingMeal();

    expect(
      await linkCalculatorEntryAndContinue(db, id, _wizard('w1')),
      MealCalculatorEntryLinkResult.refused,
    );

    expect((await db.mealDao.getMealById(id))?.status, 'waiting-for-bolus');
    expect(await db.mealWizardLinkDao.forMeal(id), isEmpty);
  });

  test('a meal the continuation refuses keeps no link', () async {
    final pending = MealAddOnBolusContext(
      originalStatus: 'eating-then-bolus',
      eatingStartedAt: DateTime(2026, 12, 7, 11),
      requestedAt: DateTime(2026, 12, 7, 11, 40),
      coveredCarbs: 40,
      statusCoveredCarbs: 40,
      reportedExtendedCarbs: 0,
      requestedCarbs: 12,
      requestedExtendedCarbs: 0,
      awaitingBolus: true,
      bolusConfirmed: false,
      extendedCarbsConfirmed: false,
    );
    final id = await waitingMeal(context: pending.encode());

    expect(
      await linkCalculatorEntryAndContinue(db, id, _wizard('w1')),
      MealCalculatorEntryLinkResult.refused,
    );

    expect((await db.mealDao.getMealById(id))?.status, 'waiting-for-bolus');
    expect(await db.mealWizardLinkDao.forMeal(id), isEmpty);
  });

  test('an entry without a bolus cannot stand for the meal bolus', () async {
    final id = await waitingMeal();

    expect(
      await linkCalculatorEntryAndContinue(db, id, _wizard('w0', insulin: 0)),
      MealCalculatorEntryLinkResult.refused,
    );
    expect((await db.mealDao.getMealById(id))?.status, 'waiting-for-bolus');
    expect(await db.mealWizardLinkDao.forMeal(id), isEmpty);
  });

  for (final decision in [
    MealDecision.bolusAndEatNow,
    MealDecision.eatNowBolusLater,
    // Its wait would hold the eCarbs, but continuing closes their request.
    MealDecision.bolusWaitThenEat,
  ]) {
    test('pending planned eCarbs come first for $decision', () async {
      final id = await waitingMeal(decision: decision);

      expect(
        await linkCalculatorEntryAndContinue(
          db,
          id,
          _wizard('w1'),
          extendedCarbsPending: true,
        ),
        MealCalculatorEntryLinkResult.extendedCarbsFirst,
      );
      expect((await db.mealDao.getMealById(id))?.status, 'waiting-for-bolus');
      expect(await db.mealWizardLinkDao.forMeal(id), isEmpty);
    });
  }
}
