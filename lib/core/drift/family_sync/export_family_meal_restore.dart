import '../../../common/family_sync/family_restore_manifest.dart';
import '../database_impl.dart';

/// Child-only meal facts. Workflow journals and device-local paths are excluded.
const familyMealRestoreColumns = <String, List<String>>{
  'meal_wizard_link': [
    'id',
    'dismissed',
    'meal_id',
    'remote_wizard_id',
    'remote_source',
    'relation_type',
    'created_at',
  ],
  'meal_extended_carb_link': [
    'id',
    'meal_id',
    'entry_created_at',
    'external_id',
    'request_at',
    'grams',
    'duration_minutes',
    'manual',
    'created_at',
  ],
  'ingredient': [
    'id',
    'name',
    'carbs_per_100g',
    'fat_per_100g',
    'fiber_per_100g',
    'protein_per_100g',
    'carbs_label_mode',
    'ig',
    'nutrition_confidence',
    'brand',
    'barcode',
    'is_reference',
    'created_at',
    'updated_at',
  ],
  'ingredient_origin': [
    'ingredient_id',
    'source',
    'source_id',
    'source_revision',
    'english_name',
    'display_language_code',
    'creation_method',
    'reference_scope',
    'confidence_origin',
    'source_snapshot_json',
    'provenance_json',
    'copied_from_json',
  ],
  'ingredient_portions': ['ingredient_id', 'portion_id', 'grams_per_portion'],
  'ingredient_status_history': [
    'id',
    'ingredient_id',
    'carbs_per_100g',
    'fat_per_100g',
    'fiber_per_100g',
    'protein_per_100g',
    'nutrition_confidence',
    'created_at',
  ],
  'portion': ['id', 'name', 'unit_hint'],
  'meal': [
    'id',
    'name',
    'category',
    'planned_at',
    'planned_day',
    'summarized_at',
    'consumption_confirmed_ended_at',
    'purpose',
    'status',
    'meal_template_id',
    'based_on_meal_id',
    'notes',
    'created_at',
    'updated_at',
    'add_on_bolus_context',
    'completion_decision',
    'treatment_surplus',
    'skipped_extended_carbs',
    'skipped_extended_carbs_request_at',
  ],
  'meal_advisor_result': [
    'meal_id',
    'result',
    'initial_wait_time',
    'final_wait_time',
    'wait_time_ignored',
    'extended_carbs_grams',
    'extended_carbs_delivery_mode',
    'extended_carbs_delay_minutes',
    'extended_carbs_duration_minutes',
    'decision_reason',
    'advice_source',
    'caregiver_uid',
    'caregiver_request_id',
    'version',
    'created_at',
    'updated_at',
  ],
  'meal_ingredients': [
    'id',
    'meal_id',
    'ingredient_id',
    'portion_id',
    'grams_per_portion_used',
    'amount',
    'quantity_confidence',
    'nutrition_confidence_override',
    'entry_type',
    'consumed_amount',
    'consumed_confidence',
    'created_at',
    'updated_at',
    'prep_method',
    'notes',
  ],
  'meal_snapshot': [
    'id',
    'meal_id',
    'snapshot_type',
    'total_grams',
    'total_carbs_g',
    'total_fiber_g',
    'total_net_carbs_g',
    'total_fat_g',
    'total_protein_g',
    'total_calories_kcal',
    'ingredients_count',
    'avg_quantity_confidence',
    'min_quantity_confidence',
    'carb_weighted_quantity_confidence',
    'wbt_weighted_quantity_confidence',
    'carb_weighted_nutrition_confidence',
    'wbt_weighted_nutrition_confidence',
    'carb_weighted_effective_confidence',
    'wbt_weighted_effective_confidence',
    'calculated_at',
    'created_at',
    'updated_at',
  ],
  'meal_status_history': ['id', 'meal_id', 'status', 'created_at'],
  'meal_template': [
    'id',
    'name',
    'notes',
    'created_at',
    'updated_at',
    'is_favorite',
    'created_from_meal_id',
  ],
  'meal_template_ingredients': [
    'meal_template_id',
    'ingredient_id',
    'portion_id',
    'default_amount',
    'is_optional',
    'quantity_confidence',
    'prep_method',
    'notes',
  ],
};

/// Reads a consistent meal snapshot without mutating the local database.
Future<
  ({
    FamilyRestoreManifest manifest,
    RestoreRows rows,
    int omittedLocalWizardLinks,
  })
>
exportFamilyMealRestore(
  DatabaseImpl db, {
  required String ownerUid,
  required String generationId,
}) => db.transaction(() async {
  final identity = await db
      .customSelect(
        'SELECT owner_uid, source_id FROM family_sync_identity WHERE singleton=1',
      )
      .getSingle();
  if (ownerUid.isEmpty ||
      identity.readNullable<String>('owner_uid') != ownerUid) {
    throw StateError('Restore export requires the bound child account');
  }

  final rows = <String, List<Map<String, Object?>>>{};
  for (final entry in familyMealRestoreColumns.entries) {
    final columns = entry.value.map((column) => '"$column"').join(', ');
    // The local calculator row may get a different ID when Nightscout is
    // downloaded on the new phone. Only export links with a stable identity.
    final filter = entry.key == 'meal_wizard_link'
        ? ' WHERE remote_source IS NOT NULL AND remote_wizard_id IS NOT NULL'
        : '';
    final records = await db
        .customSelect('SELECT $columns FROM "${entry.key}"$filter')
        .get();
    rows[entry.key] = List.unmodifiable(
      records.map((row) => Map<String, Object?>.unmodifiable(row.data)),
    );
  }
  final localLinks = await db
      .customSelect(
        'SELECT count(*) AS total FROM meal_wizard_link WHERE remote_wizard_id IS NULL',
      )
      .getSingle();
  final snapshot = Map<String, List<Map<String, Object?>>>.unmodifiable(rows);
  return (
    manifest: FamilyRestoreManifest.capture(
      schemaVersion: db.schemaVersion,
      sourceId: identity.read<String>('source_id'),
      generationId: generationId,
      rows: snapshot,
    ),
    rows: snapshot,
    omittedLocalWizardLinks: localLinks.read<int>('total'),
  );
});
