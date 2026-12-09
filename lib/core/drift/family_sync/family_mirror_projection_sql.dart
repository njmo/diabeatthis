import '../../../common/family_sync/family_mirror_integration.dart';

/// Integration keys are integer columns. The restore schema test checks the
/// SQLite definitions, so the separator cannot occur inside a key component.
String familyMirrorKeySql(
  FamilyMirrorIntegration integration, [
  String prefix = '',
]) => integration.keys
    .map((key) => 'CAST($prefix"$key" AS TEXT)')
    .join(" || '_' || ");

String familyMirrorPayloadSql(
  FamilyMirrorIntegration integration, [
  String prefix = '',
]) {
  String encode(Iterable<String> columns) =>
      "json_object(${columns.map((column) => "'$column', $prefix\"$column\"").join(', ')})";
  final columns = integration.columns;
  if (integration.table != 'meal') return encode(columns);
  final timedColumns = columns.where((column) => column != 'planned_day');
  final base =
      'CASE WHEN ${prefix}planned_day IS NULL THEN ${encode(timedColumns)} '
      'ELSE ${encode(columns)} END';
  // json_patch omits the optional field when there is no relevant context.
  return "json_patch($base, json_object('add_on_progress', ${familyMirrorMealAddOnProgress(prefix)} || '', "
      "'treatment_surplus', nullif(${prefix}treatment_surplus, 0)))";
}

List<String> familyMirrorProjectionDifferences(
  FamilyMirrorIntegration integration,
) => [
  for (final column in integration.columns)
    'OLD."$column" IS NOT NEW."$column"',
  if (integration.table == 'meal')
    '(${familyMirrorMealAddOnProgress('OLD.')}) IS NOT (${familyMirrorMealAddOnProgress('NEW.')})',
  if (integration.table == 'meal')
    'OLD.treatment_surplus IS NOT NEW.treatment_surplus',
];

// Export only the inputs to the shared progress state machine.
String familyMirrorMealAddOnProgress(String prefix) {
  final context = '${prefix}add_on_bolus_context';
  return """
    CASE WHEN ${prefix}status IN ('eating-extra', 'waiting-for-bolus')
      AND json_valid($context) THEN
      CASE WHEN json_extract($context, '\$.version') = 1
        AND json_type($context, '\$.originalStatus') = 'text'
        AND json_type($context, '\$.awaitingBolus') IN ('true', 'false')
      THEN json_object(
        'originalStatus', json_extract($context, '\$.originalStatus'),
        'awaitingBolus', json_extract($context, '\$.awaitingBolus') = 1
          OR (coalesce(json_extract($context, '\$.requestedExtendedCarbs'), 0) > 0
            AND coalesce(json_extract($context, '\$.extendedCarbsConfirmed'), 0) = 0),
        'additionalServing', json_extract($context, '\$.additionalServing'),
        'bolusBeforeExtra', coalesce(json_extract($context, '\$.bolusBeforeExtra'),
          coalesce(json_array_length($context, '\$.acceptedWizardKeys'), 0) > 0)
      ) END
    END
    """;
}

/// Active decisions are workflow state, not historical restore records.
const familyMirrorHistoricalMealStatuses = {
  'eaten',
  'eaten-extra',
  'eaten-bolused',
  'summarized',
  'skipped',
  'interrupted',
};

String familyMirrorHistoricalMealSql(String status) =>
    "$status IN (${familyMirrorHistoricalMealStatuses.map((value) => "'$value'").join(', ')})";

String familyMirrorEligibleSql(
  FamilyMirrorIntegration integration, [
  String prefix = '',
]) => switch (integration.table) {
  'meal_wizard_link' =>
    "COALESCE(length(trim(${prefix}remote_source)),0) > 0 AND COALESCE(length(trim(${prefix}remote_wizard_id)),0) > 0",
  'meal_advisor_result' =>
    "EXISTS (SELECT 1 FROM meal WHERE meal.id=${prefix.isEmpty ? 'meal_advisor_result.' : prefix}meal_id AND ${familyMirrorHistoricalMealSql('meal.status')})",
  _ => '1',
};
