import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime(2026, 12, 8, 18);
  late DatabaseImpl db;
  late MealCalculatorStateUseCase state;

  Future<void> wizard(
    String id,
    DateTime createdAt, {
    String? remote,
  }) => db.customStatement(
    'INSERT INTO bolus_wizard (local_id,source,created_at,carbs,nightscout_id) '
    "VALUES (?,'aaps',?,20,?)",
    [id, createdAt.millisecondsSinceEpoch, remote],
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
}
