import 'package:diabeatthis/core/domain/model/bolus_wizard.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' show DatabaseImpl;
import 'package:diabeatthis/core/drift/family_sync/export_family_meal_restore.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/features/meals/data/repositories/meal_wizard_link_repository.dart';
import 'package:diabeatthis/features/settings/data/database_backup_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('child-only export preserves private meal facts on restore', () async {
    final source = DatabaseImpl(NativeDatabase.memory());
    final target = DatabaseImpl(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);

    final sourceId = await FamilyMirrorOutbox(source).bindOwner('child');
    await source.customStatement(
      "INSERT INTO meal (id,name,completion_decision,add_on_bolus_context) "
      "VALUES (1,'Lunch',?,?)",
      ['{"version":1}', '{"additionalServing":0.5}'],
    );
    await source.mealDao.updateMealStatus(1, 'eating');
    await source.customStatement(
      'INSERT INTO meal_extended_carb_link '
      '(meal_id,entry_created_at,grams,duration_minutes,manual) '
      'VALUES (1,1000,15,90,1)',
    );
    await expectLater(
      exportFamilyMealRestore(source, ownerUid: 'other', generationId: 'first'),
      throwsStateError,
    );
    final exported = await exportFamilyMealRestore(
      source,
      ownerUid: 'child',
      generationId: 'first',
    );
    exported.manifest.verify(
      expectedSchemaVersion: target.schemaVersion,
      expectedSourceId: sourceId,
      expectedGenerationId: 'first',
      expectedTables: familyMealRestoreColumns.keys.toSet(),
      rows: exported.rows,
    );
    expect(exported.rows['meal_wizard_link'], isEmpty);
    expect(exported.rows['family_meal_decision_receipts'], isNull);
    expect(
      () => exported.rows['meal']!.single['name'] = 'Changed',
      throwsUnsupportedError,
    );

    await DatabaseBackupService(target).importFromJson({
      'formatVersion': DatabaseBackupService.formatVersion,
      'scope': 'full',
      'tables': exported.rows,
    });
    final meal = await target.mealDao.getMealById(1);
    expect(meal?.completionDecision, '{"version":1}');
    expect(meal?.addOnBolusContext, '{"additionalServing":0.5}');
    final link = await target.select(target.mealExtendedCarbLink).getSingle();
    expect(link.manual, isTrue);
    expect(await target.select(target.mealStatusHistory).get(), hasLength(1));
  });

  test('preserves source-scoped links and reports local-only links', () async {
    final source = DatabaseImpl(NativeDatabase.memory());
    final target = DatabaseImpl(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    await FamilyMirrorOutbox(source).bindOwner('child');
    await source.customStatement(
      "INSERT INTO meal (id,name) VALUES (1,'Lunch')",
    );
    await source.customStatement(
      "INSERT INTO bolus_wizard (local_id,source,created_at) "
      "VALUES ('old-remote','cloud',1000),('old-local','aaps',2000)",
    );
    await source.customStatement(
      "INSERT INTO meal_wizard_link "
      "(id,meal_id,local_wizard_id,remote_wizard_id,remote_source,relation_type,dismissed) "
      "VALUES (1,1,'old-remote','w1','https://a.example','initial',0),"
      "(2,1,NULL,'w1','https://b.example','correction',1),"
      "(3,1,'old-local',NULL,NULL,'continuation',0)",
    );

    final exported = await exportFamilyMealRestore(
      source,
      ownerUid: 'child',
      generationId: 'first',
    );
    expect(exported.omittedLocalWizardLinks, 1);
    expect(exported.rows['meal_wizard_link'], hasLength(2));
    await DatabaseBackupService(target).importFromJson({
      'formatVersion': DatabaseBackupService.formatVersion,
      'scope': 'full',
      'tables': exported.rows,
    });
    final links = await target.select(target.mealWizardLink).get();
    expect(links.map((row) => row.id), unorderedEquals([1, 2]));
    final active = links.singleWhere((row) => row.id == 1);
    final dismissed = links.singleWhere((row) => row.id == 2);
    expect(active.localWizardId, isNull);
    expect(active.remoteSource, 'https://a.example');
    expect(active.remoteWizardId, 'w1');
    expect(active.dismissed, isFalse);
    expect(dismissed.remoteSource, 'https://b.example');
    expect(dismissed.dismissed, isTrue);
    expect(dismissed.relationType, 'correction');
    final fetchedAgain = BolusWizard(
      localId: 'new-device-id',
      remoteSource: 'https://a.example',
      nightscoutObjectId: 'w1',
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      date: null,
      glucose: 0,
      units: null,
      notes: null,
      calculatorResult: null,
    );
    final matches = await MealWizardLinkRepository(
      target,
    ).forWizards([fetchedAgain]);
    expect(matches.single.id, active.id);
  });
}
