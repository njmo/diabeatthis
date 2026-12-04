import 'dart:io';

import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/drift.dart' show MigrationStrategy;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class Version55Database extends DatabaseImpl {
  Version55Database(super.executor);

  @override
  int get schemaVersion => 55;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        'ALTER TABLE meal DROP COLUMN skipped_extended_carbs',
      );
    },
  );
}

void main() {
  test('version 56 adds skipped eCarbs without marking existing meals', () async {
    final directory = await Directory.systemTemp.createTemp(
      'meal-skipped-ecarbs-migration-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/database.sqlite');
    final old = Version55Database(NativeDatabase(file));
    await old.customStatement(
      "INSERT INTO meal (id,name,planned_at,status,treatment_surplus) VALUES (1,'Lunch',1000,'summarized',1)",
    );
    await old.close();

    final db = DatabaseImpl(NativeDatabase(file));
    addTearDown(db.close);
    final meal = (await db.mealDao.getMealById(1))!;
    expect(db.schemaVersion, greaterThanOrEqualTo(56));
    expect(meal.status, 'summarized');
    expect(meal.treatmentSurplus, isTrue);
    expect(meal.skippedExtendedCarbs, isNull);
  });
}
