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

class Version58Database extends DatabaseImpl {
  Version58Database(super.executor);

  @override
  int get schemaVersion => 58;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        'ALTER TABLE meal_extended_carb_link DROP COLUMN manual',
      );
    },
  );
}

class Version59Database extends DatabaseImpl {
  Version59Database(super.executor);

  @override
  int get schemaVersion => 59;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement('ALTER TABLE extended_carb DROP COLUMN is_valid');
      await customStatement(
        'ALTER TABLE extended_carb DROP COLUMN modified_at',
      );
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

  test('the manual marker preserves existing automatic links', () async {
    final directory = await Directory.systemTemp.createTemp(
      'meal-manual-extended-carb-migration-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/database.sqlite');
    final old = Version58Database(NativeDatabase(file));
    await old.customStatement(
      "INSERT INTO meal (id,name,planned_at,status) VALUES (1,'Lunch',1000,'summarized')",
    );
    await old.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (1,5000,15,120)',
    );
    await old.close();

    final db = DatabaseImpl(NativeDatabase(file));
    addTearDown(db.close);
    final link = await db.select(db.mealExtendedCarbLink).getSingle();
    expect(link.mealId, 1);
    expect(link.entryCreatedAt, 5000);
    expect(link.manual, isFalse);
  });

  test(
    'existing mirrored eCarbs remain valid after adding invalidations',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'meal-extended-carb-validity-migration-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/database.sqlite');
      final old = Version59Database(NativeDatabase(file));
      await old.customStatement(
        "INSERT INTO extended_carb (source,created_at,carbs,duration_minutes) VALUES ('aaps',5000,15,120)",
      );
      await old.close();

      final db = DatabaseImpl(NativeDatabase(file));
      addTearDown(db.close);
      final entry = await db.select(db.extendedCarb).getSingle();
      expect(entry.isValid, isTrue);
      expect(entry.carbs, 15);
      expect(entry.modifiedAt, isNull);
    },
  );
}
