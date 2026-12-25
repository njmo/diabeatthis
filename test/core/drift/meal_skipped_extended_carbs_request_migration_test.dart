import 'dart:io';

import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/drift.dart' show MigrationStrategy;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class Version57Database extends DatabaseImpl {
  Version57Database(super.executor);

  @override
  int get schemaVersion => 57;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        'ALTER TABLE meal DROP COLUMN skipped_extended_carbs_request_at',
      );
    },
  );
}

void main() {
  test('version 58 adds the skipped eCarbs request marker', () async {
    final directory = await Directory.systemTemp.createTemp(
      'meal-skipped-request-migration-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/database.sqlite');
    final old = Version57Database(NativeDatabase(file));
    await old.customStatement(
      "INSERT INTO meal (id,name,planned_at,status,skipped_extended_carbs) VALUES (1,'Lunch',1000,'summarized',15)",
    );
    await old.close();

    final db = DatabaseImpl(NativeDatabase(file));
    addTearDown(db.close);
    expect(db.schemaVersion, greaterThanOrEqualTo(58));
    final meal = (await db.mealDao.getMealById(1))!;
    expect(meal.skippedExtendedCarbs, 15);
    expect(meal.skippedExtendedCarbsRequestAt, isNull);
  });
}
