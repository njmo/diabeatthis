bool familyPlanTargetsKind(String type, String kind) => switch (kind) {
  'meals' => type.endsWith('Meal'),
  'activityOccurrences' => [
    'planActivity',
    'confirmActivity',
    'moveActivity',
    'skipActivity',
  ].contains(type),
  'activitySchedules' => familyPlanChangesActivitySchedule(type),
  'activities' => [
    'createActivity',
    'updateActivity',
    'createActivitySchedule',
  ].contains(type),
  'activityLogs' => ['startActivity', 'logActivity'].contains(type),
  _ => false,
};

/// Ingredient proposals are shown only in the ingredient collection.
bool isIngredientCatalogPlan(Map plan) => plan['type'] == 'createIngredient';

String? familyPlanResultKind(String type) => switch (type) {
  'createMeal' || 'updateMeal' => 'meals',
  'planActivity' ||
  'confirmActivity' ||
  'moveActivity' ||
  'skipActivity' => 'activityOccurrences',
  'createActivity' || 'updateActivity' => 'activities',
  'createActivitySchedule' ||
  'updateActivitySchedule' ||
  'setActivityScheduleEnabled' => 'activitySchedules',
  'startActivity' || 'logActivity' => 'activityLogs',
  'createIngredient' => 'ingredients',
  _ => null,
};

bool familyPlanLocksRecord(Map plan, String kind, int id) =>
    plan['status'] == 'pending' &&
    (plan['targetId'] == id &&
            familyPlanTargetsKind(plan['type'] as String, kind) ||
        plan['resultId'] == id &&
            familyPlanResultKind(plan['type'] as String) == kind);

bool familyPlanChangesActivitySchedule(Object? type) =>
    type == 'setActivityScheduleEnabled' || type == 'updateActivitySchedule';
