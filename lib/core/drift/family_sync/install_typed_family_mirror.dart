import 'package:drift/drift.dart';

import '../../../common/family_sync/family_mirror_integration.dart';
import 'family_mirror_projection_sql.dart';

/// Install after the family identity, integration tables and sync flags exist.
Future<void> installTypedFamilyMirror(
  GeneratedDatabase db,
) => db.transaction(() async {
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS typed_family_mirror_pending_closure (
      owner_uid TEXT NOT NULL,
      source_id TEXT NOT NULL,
      consent_revision INTEGER NOT NULL,
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(owner_uid, source_id)
    )
    ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS typed_family_mirror_executor (
      singleton INTEGER PRIMARY KEY CHECK(singleton=1),
      assignment INTEGER NOT NULL,
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0
    )
    ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS typed_family_mirror_document_key (
      owner_uid TEXT NOT NULL, source_id TEXT NOT NULL,
      kind TEXT NOT NULL, entity_id TEXT NOT NULL, mirror_id TEXT NOT NULL,
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(owner_uid, source_id, kind, entity_id),
      UNIQUE(owner_uid, source_id, mirror_id)
    )
    ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS typed_caregiver_ingredient_receipt (
      owner_uid TEXT NOT NULL, source_id TEXT NOT NULL,
      consent_revision INTEGER NOT NULL, operation_id TEXT NOT NULL,
      request TEXT NOT NULL, local_id INTEGER NOT NULL,
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(owner_uid, source_id, consent_revision, operation_id)
    )
    ''');
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS typed_caregiver_operation_rejection (
      owner_uid TEXT NOT NULL, source_id TEXT NOT NULL,
      consent_revision INTEGER NOT NULL, operation_id TEXT NOT NULL,
      kind TEXT NOT NULL, reason TEXT NOT NULL,
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(owner_uid, source_id, consent_revision, operation_id)
    )
    ''');
  for (final table in [
    'typed_family_mirror_document_key',
    'typed_caregiver_ingredient_receipt',
  ]) {
    final columns = await db.customSelect('PRAGMA table_info("$table")').get();
    final names = columns.map((column) => column.read<String>('name')).toSet();
    for (final flag in ['is_synced', 'is_deleted']) {
      if (!names.contains(flag)) {
        await db.customStatement(
          'ALTER TABLE "$table" ADD COLUMN $flag INTEGER NOT NULL DEFAULT 0',
        );
      }
    }
  }
  await db.customStatement('''
        CREATE TABLE IF NOT EXISTS typed_family_mirror_changes (
          kind TEXT NOT NULL, entity_id TEXT NOT NULL, token TEXT NOT NULL,
          queue_seq INTEGER NOT NULL DEFAULT 0,
          rejected_token TEXT,
          is_synced INTEGER NOT NULL DEFAULT 0 CHECK(is_synced IN (0, 1)),
          is_deleted INTEGER NOT NULL DEFAULT 0 CHECK(is_deleted IN (0, 1)),
          PRIMARY KEY(kind, entity_id)
        )
      ''');
  final changeColumns = await db
      .customSelect('PRAGMA table_info(typed_family_mirror_changes)')
      .get();
  if (!changeColumns.any(
    (column) => column.read<String>('name') == 'rejected_token',
  )) {
    await db.customStatement(
      'ALTER TABLE typed_family_mirror_changes ADD COLUMN rejected_token TEXT',
    );
  }
  if (!changeColumns.any(
    (column) => column.read<String>('name') == 'queue_seq',
  )) {
    await db.customStatement('''
      ALTER TABLE typed_family_mirror_changes ADD COLUMN queue_seq INTEGER NOT NULL DEFAULT 0
    ''');
    await db.customStatement(
      'UPDATE typed_family_mirror_changes SET queue_seq=rowid',
    );
  }
  await db.customStatement('''
        CREATE INDEX IF NOT EXISTS typed_family_mirror_capture_sequence
        ON typed_family_mirror_changes(queue_seq)
      ''');
  await db.customStatement('''
        CREATE INDEX IF NOT EXISTS typed_family_mirror_pending
        ON typed_family_mirror_changes(kind, entity_id) WHERE is_synced=0
      ''');
  await db.customStatement('''
        CREATE TABLE IF NOT EXISTS typed_family_mirror_generation (
          singleton INTEGER PRIMARY KEY CHECK(singleton=1),
          owner_uid TEXT NOT NULL, source_id TEXT NOT NULL,
          consent_revision INTEGER NOT NULL,
          is_synced INTEGER NOT NULL DEFAULT 0,
          is_deleted INTEGER NOT NULL DEFAULT 0
        )
      ''');
  await db.customStatement('''
        CREATE TABLE IF NOT EXISTS typed_family_mirror_destination (
          singleton INTEGER PRIMARY KEY CHECK(singleton=1),
          family_id TEXT NOT NULL,
          is_synced INTEGER NOT NULL DEFAULT 0,
          is_deleted INTEGER NOT NULL DEFAULT 0
        )
      ''');
  await db.customStatement('''
        CREATE TABLE IF NOT EXISTS typed_family_mirror_export_migrations (
          name TEXT PRIMARY KEY,
          is_synced INTEGER NOT NULL DEFAULT 0,
          is_deleted INTEGER NOT NULL DEFAULT 0
        )
      ''');
  await db.customStatement('''
    UPDATE typed_family_mirror_changes
    SET is_synced=0, token=lower(hex(randomblob(16)))
    WHERE kind='meals' AND is_deleted=0 AND NOT EXISTS (
      SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='meal-history-sort-key'
    )
  ''');
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('meal-history-sort-key')",
  );
  await db.customStatement('''
    UPDATE typed_family_mirror_changes
    SET is_synced=0, token=lower(hex(randomblob(16)))
    WHERE kind='ingredients' AND is_deleted=0 AND NOT EXISTS (
      SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='ingredient-search-prefixes'
    )
  ''');
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('ingredient-search-prefixes')",
  );
  await db.customStatement('''
    UPDATE typed_family_mirror_changes
    SET is_synced=0, token=lower(hex(randomblob(16)))
    WHERE kind='meals' AND is_deleted=0 AND NOT EXISTS (
      SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='meal-decision-change-token'
    )
    ''');
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('meal-decision-change-token')",
  );
  final hasOrderedCapture = await db.customSelect('''
    SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='ordered-capture'
    ''').getSingleOrNull();
  final hasMealIngredientVersion = await db.customSelect('''
    SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='meal-ingredient-version'
    ''').getSingleOrNull();
  final meal = familyMirrorIntegrations.singleWhere(
    (entry) => entry.table == 'meal',
  );
  String invalidateMeal(String row, {String condition = '1'}) =>
      '''
    ${upsertTypedFamilyMirrorChanges(meal, 'CAST($row.meal_id AS TEXT)', where: '$condition AND EXISTS (SELECT 1 FROM meal WHERE id=$row.meal_id)')};
    UPDATE meal SET is_synced=0 WHERE id=$row.meal_id AND $condition
      AND is_synced<>0 AND EXISTS (SELECT 1 FROM typed_family_mirror_generation);
  ''';
  final advisor = familyMirrorIntegrations.singleWhere(
    (entry) => entry.kind == 'mealAdvisorResults',
  );
  final historyMigration = await db
      .customSelect(
        "SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='history-projections-v1'",
      )
      .getSingleOrNull();
  final historicalCaptureV2 = await db
      .customSelect(
        "SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='history-projection-capture-v2'",
      )
      .getSingleOrNull();
  String hasLiveHistoryChange(
    FamilyMirrorIntegration integration,
    String key,
  ) =>
      "EXISTS (SELECT 1 FROM typed_family_mirror_changes WHERE kind='${integration.kind}' AND entity_id=$key AND is_deleted=0)";
  for (final integration in familyMirrorIntegrations) {
    final table = integration.table;
    final oldKey = familyMirrorKeySql(integration, 'OLD.');
    final newKey = familyMirrorKeySql(integration, 'NEW.');
    final sameRow = integration.keys
        .map((key) => '"$key" = NEW."$key"')
        .join(' AND ');
    final differences = familyMirrorProjectionDifferences(integration);
    for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
      final deleting = event == 'DELETE';
      final updating = event == 'UPDATE';
      final changed = updating ? 'WHEN ${differences.join(' OR ')}' : '';
      final trigger = 'typed_family_mirror_${table}_${event.toLowerCase()}';
      final affectsMealVersion = table == 'meal_ingredients';
      final historyEligibility = familyMirrorEligibleSql(integration, 'NEW.');
      final conditionalHistory = historyEligibility != '1';
      if (hasOrderedCapture == null ||
          affectsMealVersion && hasMealIngredientVersion == null ||
          table == 'meal' && historyMigration == null ||
          historicalCaptureV2 == null &&
              (table == 'meal' || conditionalHistory)) {
        await db.customStatement('DROP TRIGGER IF EXISTS "$trigger"');
      }
      await db.customStatement('''
            CREATE TRIGGER IF NOT EXISTS "$trigger"
            AFTER $event ON "$table" $changed BEGIN
              ${upsertTypedFamilyMirrorChanges(integration, deleting ? oldKey : newKey, deleted: deleting, where: deleting ? (conditionalHistory ? hasLiveHistoryChange(integration, oldKey) : '1') : historyEligibility)};
              ${!deleting && historyEligibility != '1' ? '${upsertTypedFamilyMirrorChanges(integration, newKey, deleted: true, where: 'NOT ($historyEligibility) AND ${hasLiveHistoryChange(integration, newKey)}')};' : ''}
              ${table == 'meal' && updating ? '''
                ${upsertTypedFamilyMirrorChanges(advisor, 'CAST(meal_id AS TEXT)', from: 'FROM meal_advisor_result', where: 'meal_id=NEW.id AND (${familyMirrorHistoricalMealSql('OLD.status')}) IS NOT (${familyMirrorHistoricalMealSql('NEW.status')}) AND ${familyMirrorHistoricalMealSql('NEW.status')}')};
                ${upsertTypedFamilyMirrorChanges(advisor, 'CAST(meal_id AS TEXT)', deleted: true, from: 'FROM meal_advisor_result', where: 'meal_id=NEW.id AND (${familyMirrorHistoricalMealSql('OLD.status')}) IS NOT (${familyMirrorHistoricalMealSql('NEW.status')}) AND NOT (${familyMirrorHistoricalMealSql('NEW.status')}) AND ${hasLiveHistoryChange(advisor, 'CAST(meal_advisor_result.meal_id AS TEXT)')}')};
                UPDATE meal_advisor_result SET is_synced=0 WHERE meal_id=NEW.id AND (${familyMirrorHistoricalMealSql('OLD.status')}) IS NOT (${familyMirrorHistoricalMealSql('NEW.status')}) AND EXISTS (SELECT 1 FROM typed_family_mirror_generation);
              ''' : ''}
              ${updating ? '${upsertTypedFamilyMirrorChanges(integration, oldKey, deleted: true, where: '$oldKey IS NOT $newKey${conditionalHistory ? ' AND ${hasLiveHistoryChange(integration, oldKey)}' : ''}')};' : ''}
              ${affectsMealVersion ? invalidateMeal(deleting ? 'OLD' : 'NEW') : ''}
              ${affectsMealVersion && updating ? invalidateMeal('OLD', condition: 'OLD.meal_id IS NOT NEW.meal_id') : ''}
              ${deleting ? '' : '''
                UPDATE "$table" SET is_synced=0, is_deleted=0
                WHERE $sameRow
                  AND (is_synced<>0 OR is_deleted<>0)
                  AND EXISTS (SELECT 1 FROM typed_family_mirror_generation);
              '''}
            END
          ''');
    }
  }
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('history-projection-capture-v2')",
  );
  final historicalBackfill = await db
      .customSelect(
        "SELECT 1 FROM typed_family_mirror_export_migrations WHERE name='history-projections-v1'",
      )
      .getSingleOrNull();
  if (historicalBackfill == null) {
    for (final integration in familyMirrorIntegrations.where(
      (entry) => const {
        'mealWizardLinks',
        'mealAdvisorResults',
        'stressEvents',
      }.contains(entry.kind),
    )) {
      final eligible = familyMirrorEligibleSql(integration);
      await db.customStatement(
        upsertTypedFamilyMirrorChanges(
          integration,
          familyMirrorKeySql(integration),
          from: 'FROM "${integration.table}"',
          where: eligible,
        ),
      );
      await db.customStatement(
        'UPDATE "${integration.table}" SET is_synced=0 WHERE $eligible',
      );
    }
    await db.customStatement(
      "INSERT INTO typed_family_mirror_export_migrations(name) VALUES('history-projections-v1')",
    );
  }
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('ordered-capture')",
  );
  await db.customStatement(
    "INSERT OR IGNORE INTO typed_family_mirror_export_migrations(name) VALUES('meal-ingredient-version')",
  );
});

String upsertTypedFamilyMirrorChanges(
  FamilyMirrorIntegration integration,
  String key, {
  bool deleted = false,
  String from = '',
  String where = '1',
}) =>
    '''
  INSERT INTO typed_family_mirror_changes(kind, entity_id, token, is_deleted, queue_seq)
  SELECT '${integration.kind}', $key, lower(hex(randomblob(16))), ${deleted ? 1 : 0},
    (SELECT COALESCE(MAX(queue_seq), 0)+1 FROM typed_family_mirror_changes)
  $from WHERE $where
  ON CONFLICT(kind, entity_id) DO UPDATE SET
    queue_seq=excluded.queue_seq,
    token=excluded.token, is_synced=0, is_deleted=excluded.is_deleted
''';
