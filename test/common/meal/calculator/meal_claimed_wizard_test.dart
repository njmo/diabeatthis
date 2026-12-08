import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller_provider.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime(2026, 12, 8, 18);
  late DatabaseImpl db;
  late MealCalculatorStateUseCase state;

  Future<void> wizard(String id, DateTime createdAt, {String? remote}) =>
      db.customStatement(
        'INSERT INTO bolus_wizard '
        '(local_id,source,created_at,carbs,nightscout_id,remote_source) '
        "VALUES (?,'aaps',?,20,?,?)",
        [
          id,
          createdAt.millisecondsSinceEpoch,
          remote,
          remote == null ? null : 'nightscout',
        ],
      );

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    state = MealCalculatorStateUseCase(db);
    await db.customStatement(
      "INSERT INTO meal (id,name,planned_at,status) VALUES (1,'Lunch',?,'waiting-for-bolus'),(2,'Snack',?,'bolused-eating')",
      [at.millisecondsSinceEpoch, at.millisecondsSinceEpoch],
    );
  });
  tearDown(() => db.close());

  test('calculator entries linked to another meal are claimed', () async {
    await wizard('other', at);
    await wizard('own', at.add(const Duration(minutes: 1)));
    await wizard('free', at.add(const Duration(minutes: 2)));
    await wizard(
      'remote',
      at.add(const Duration(minutes: 3)),
      remote: 'ns-remote',
    );
    await wizard('dismissed', at.add(const Duration(minutes: 4)));
    await db.mealWizardLinkDao.link(
      mealId: 2,
      localWizardId: 'other',
      relationType: 'initial',
    );
    await db.mealWizardLinkDao.link(
      mealId: 1,
      localWizardId: 'own',
      relationType: 'initial',
    );
    await db.customStatement(
      "INSERT INTO meal_wizard_link (meal_id,remote_wizard_id,remote_source,relation_type) VALUES (2,'ns-remote','nightscout','initial')",
    );
    await db.customStatement(
      "INSERT INTO meal_wizard_link (meal_id,local_wizard_id,relation_type,dismissed) VALUES (2,'dismissed','initial',1)",
    );

    expect(await state.readClaimedWizardTimes(1), {
      at.millisecondsSinceEpoch,
      at.add(const Duration(minutes: 3)).millisecondsSinceEpoch,
    });
  });

  test(
    'a link of another meal resolved only remotely leaves ownership unknown',
    () async {
      await db.customStatement(
        "INSERT INTO meal_wizard_link (meal_id,remote_wizard_id,remote_source,relation_type) VALUES (2,'ns-missing','nightscout','initial')",
      );

      await expectLater(state.readClaimedWizardTimes(1), throwsStateError);
    },
  );

  test('an old unresolved link does not hide ownership forever', () async {
    final old = DateTime.now().subtract(const Duration(days: 2));
    await db.customStatement(
      "INSERT INTO meal_wizard_link (meal_id,remote_wizard_id,remote_source,relation_type,created_at) VALUES (2,'ns-old','nightscout','initial',?)",
      [old.millisecondsSinceEpoch],
    );

    expect(await state.readClaimedWizardTimes(1), isEmpty);
  });

  test('linking a calculator entry refreshes the meal calculator', () async {
    await wizard('late', at);
    final events = <void>[];
    final subscription = mealCalculatorRefreshTriggers(db).listen(events.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    final before = events.length;

    await db.mealWizardLinkDao.link(
      mealId: 2,
      localWizardId: 'late',
      relationType: 'initial',
    );
    await pumpEventQueue();

    expect(events.length, greaterThan(before));
  });

  test('a remote ID of another source does not claim an entry', () async {
    await db.customStatement(
      "INSERT INTO bolus_wizard (local_id,source,created_at,carbs,nightscout_id,remote_source) "
      "VALUES ('mine','aaps',?,20,'ns-1','nightscout')",
      [at.millisecondsSinceEpoch],
    );
    await db.customStatement(
      "INSERT INTO bolus_wizard (local_id,source,created_at,carbs,nightscout_id,remote_source) "
      "VALUES ('theirs','aaps',?,20,'ns-1','tidepool')",
      [at.add(const Duration(minutes: 1)).millisecondsSinceEpoch],
    );
    await db.customStatement(
      "INSERT INTO meal_wizard_link (meal_id,remote_wizard_id,remote_source,relation_type) VALUES (2,'ns-1','tidepool','initial')",
    );

    expect(await state.readClaimedWizardTimes(1), {
      at.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
    });
  });
}
