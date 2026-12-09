import '../../../common/family_sync/family_mirror_integration.dart';
import '../database_impl.dart';
import 'family_mirror_projection_sql.dart';
import 'family_mirror_transport_mode.dart';

/// Capture is transactional with domain writes, including writes by foreground.
/// Bookkeeping is independent of the legacy is_synced flags.
Future<void> installFamilyMirrorSchema(
  DatabaseImpl db,
) => db.transaction(() async {
  const legacyCapture =
      'NOT EXISTS (SELECT 1 FROM family_mirror_transport_mode WHERE singleton=1 AND typed=1)';
  await db.customStatement('''
    CREATE TABLE IF NOT EXISTS family_mirror_transport_mode (
      singleton INTEGER PRIMARY KEY CHECK(singleton=1),
      typed INTEGER NOT NULL CHECK(typed IN (0, 1)),
      is_synced INTEGER NOT NULL DEFAULT 0,
      is_deleted INTEGER NOT NULL DEFAULT 0
    )
    ''');
  await db.customStatement('''CREATE TABLE IF NOT EXISTS family_sync_identity (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), source_id TEXT NOT NULL,
    owner_uid TEXT, enabled INTEGER NOT NULL DEFAULT 0, enabled_revision INTEGER NOT NULL DEFAULT 0,
    device_lease TEXT, conflict_state TEXT, conflict_remote_source_id TEXT)''');
  final identityColumns = await db
      .customSelect('PRAGMA table_info(family_sync_identity)')
      .get();
  final identityColumnNames = identityColumns
      .map((column) => column.read<String>('name'))
      .toSet();
  for (final column in [
    'device_lease',
    'conflict_state',
    'conflict_remote_source_id',
  ]) {
    if (!identityColumnNames.contains(column)) {
      await db.customStatement(
        'ALTER TABLE family_sync_identity ADD COLUMN $column TEXT',
      );
    }
  }
  await db.customStatement(
    "INSERT OR IGNORE INTO family_sync_identity(singleton, source_id) VALUES(1, lower(hex(randomblob(16))))",
  );
  await db.customStatement(
    "CREATE TABLE IF NOT EXISTS family_cloud_connection(singleton INTEGER PRIMARY KEY CHECK(singleton=1),owner_uid TEXT,state TEXT NOT NULL DEFAULT 'connecting',updated_at INTEGER NOT NULL DEFAULT 0)",
  );
  await db.customStatement(
    'INSERT OR IGNORE INTO family_cloud_connection(singleton) VALUES(1)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS family_plan_submissions(owner_uid TEXT PRIMARY KEY,payload TEXT NOT NULL)',
  );
  await db.customStatement('''CREATE TABLE IF NOT EXISTS family_workflow_lock (
    id INTEGER PRIMARY KEY AUTOINCREMENT,kind TEXT NOT NULL,entity_id INTEGER NOT NULL,
    phase TEXT NOT NULL,active INTEGER NOT NULL,updated_at INTEGER NOT NULL,
    UNIQUE(kind,entity_id))''');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS family_plan_notification_cancellations(operation_id TEXT NOT NULL,occurrence_id INTEGER NOT NULL,cleared INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(operation_id,occurrence_id))',
  );
  final legacyPlanJournal = await db
      .customSelect(
        "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='family_plan_journal'",
      )
      .getSingleOrNull();
  if (legacyPlanJournal != null) {
    await db.customStatement('''
      INSERT OR IGNORE INTO family_plan_notification_cancellations(operation_id, occurrence_id)
      SELECT operation_id, cancel_occurrence_id FROM family_plan_journal
      WHERE cancel_occurrence_id IS NOT NULL AND notification_cleared=0
      ''');
  }
  // Remove any pre-release historical records from legacy queues even
  // while a cutover build waits for its typed grant.
  final legacyOutbox = await db
      .customSelect(
        "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='family_sync_outbox'",
      )
      .getSingleOrNull();
  if (legacyOutbox != null) {
    for (final kind in familyMirrorTypedOnlyKinds) {
      await db.customStatement('DELETE FROM family_sync_outbox WHERE kind=?', [
        kind,
      ]);
    }
  }
  if (await requiresTypedFamilyMirror(db)) {
    await retireLegacyMirrorCapture(db);
    if (await usesTypedFamilyMirror(db)) {
      await db.customStatement('DROP TABLE IF EXISTS family_sync_outbox');
    }
    return;
  }
  await db.customStatement('''CREATE TABLE IF NOT EXISTS family_sync_outbox (
    kind TEXT NOT NULL, entity_id TEXT NOT NULL, revision INTEGER NOT NULL,
    acknowledged_revision INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0,
    payload TEXT, PRIMARY KEY(kind,entity_id))''');
  final oldTriggers = {
    for (final row
        in await db
            .customSelect(
              "SELECT name,sql FROM sqlite_master WHERE type='trigger' AND name GLOB 'family_sync_*'",
            )
            .get())
      row.read<String>('name'): row.read<String>('sql'),
  };
  // Never send the new historical kinds through legacy, unscoped transport.
  // Remove any pre-release captures left by earlier app builds.
  for (final integration in familyMirrorIntegrations.where(
    (entry) => familyMirrorTypedOnlyKinds.contains(entry.kind),
  )) {
    for (final event in ['insert', 'update', 'delete']) {
      await db.customStatement(
        'DROP TRIGGER IF EXISTS "family_sync_${integration.table}_$event"',
      );
    }
  }
  for (final integration in legacyFamilyMirrorIntegrations) {
    final table = integration.table;
    final mealTrigger = table == 'meal'
        ? oldTriggers['family_sync_meal_update']
        : null;
    final upgradeMealExport =
        mealTrigger != null && !mealTrigger.contains("'treatment_surplus'");
    for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
      final deleted = event == 'DELETE';
      final prefix = deleted ? 'OLD.' : 'NEW.';
      final differences = familyMirrorProjectionDifferences(integration);
      final condition = event == 'UPDATE'
          ? '$legacyCapture AND (${differences.join(' OR ')})'
          : legacyCapture;
      final trigger = 'family_sync_${table}_${event.toLowerCase()}';
      final previous = oldTriggers[trigger];
      if (upgradeMealExport ||
          previous != null &&
              (!previous.contains(legacyCapture) ||
                  previous.contains('mealAdvisorResults'))) {
        await db.customStatement('DROP TRIGGER IF EXISTS "$trigger"');
      }
      await db.customStatement('''CREATE TRIGGER IF NOT EXISTS "$trigger"
        AFTER $event ON "$table" WHEN $condition BEGIN
        INSERT INTO family_sync_outbox(kind,entity_id,revision,deleted,payload)
        VALUES('${integration.kind}',${familyMirrorKeySql(integration, prefix)},1,${deleted ? 1 : 0},${deleted ? 'NULL' : familyMirrorPayloadSql(integration, prefix)})
        ON CONFLICT(kind,entity_id) DO UPDATE SET revision=revision+1,deleted=excluded.deleted,payload=excluded.payload;
        END''');
    }
    if (upgradeMealExport) {
      await db.customStatement("""
        INSERT INTO family_sync_outbox(kind,entity_id,revision,deleted,payload)
        SELECT 'meals', ${familyMirrorKeySql(integration, '')},1,0,${familyMirrorPayloadSql(integration, '')} FROM meal
        WHERE $legacyCapture AND ((${familyMirrorMealAddOnProgress('')}) IS NOT NULL OR treatment_surplus = 1)
        ON CONFLICT(kind,entity_id) DO UPDATE SET
          revision=revision+1,deleted=0,payload=excluded.payload
        WHERE family_sync_outbox.payload IS NOT excluded.payload
        """);
    }
    // Existing databases need a complete first export, regardless of old flags.
    await db.customStatement(
      '''INSERT OR IGNORE INTO family_sync_outbox(kind,entity_id,revision,deleted,payload)
      SELECT '${integration.kind}',${familyMirrorKeySql(integration, '')},1,0,${familyMirrorPayloadSql(integration, '')} FROM "$table"
      WHERE $legacyCapture''',
    );
  }
});
