import 'dart:io';

import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/drift.dart' show MigrationStrategy;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class Version56Database extends DatabaseImpl {
  Version56Database(super.executor);

  @override
  int get schemaVersion => 56;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement('DROP TABLE meal_extended_carb_link');
    },
  );
}

void main() {
  test('version 57 adds empty eCarbs links to an existing database', () async {
    final directory = await Directory.systemTemp.createTemp(
      'meal-extended-carb-link-migration-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/database.sqlite');
    final old = Version56Database(NativeDatabase(file));
    await old.customStatement(
      "INSERT INTO meal (id,name,planned_at,status) VALUES (1,'Lunch',1000,'summarized')",
    );
    await old.close();

    final db = DatabaseImpl(NativeDatabase(file));
    addTearDown(db.close);
    expect(db.schemaVersion, greaterThanOrEqualTo(57));
    expect(await db.select(db.mealExtendedCarbLink).get(), isEmpty);
    await db.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (1,5000,15,120)',
    );
    await expectLater(
      db.customStatement(
        'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (1,5000,10,120)',
      ),
      throwsA(anything),
      reason: 'one entry belongs to at most one meal',
    );
    final indexes = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='meal_extended_carb_link'",
        )
        .get();
    expect(
      indexes.map((row) => row.read<String>('name')),
      contains('idx_meal_extended_carb_link_meal'),
    );
  });
}
