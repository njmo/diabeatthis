import '../../core/domain/model/meal.dart';
import '../../core/domain/model/meal_plan_day.dart';
import '../../features/activity/data/drafts/activity_entry_action.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../../features/meals/data/drafts/meal_draft.dart';
import '../../features/meals/data/models/retrospective_meal_timing.dart';
import '../app_mode/application_permissions.dart';
import '../l10n/language.dart';
import 'activity_schedule_values.dart';
import 'family_activity_reference.dart';
import 'family_ingredient_draft_values.dart';
import 'planning_repository.dart';

/// Only canonical references travel to the backend; child execution is excluded.
class FirebasePlanningRepository implements PlanningRepository {
  FirebasePlanningRepository({
    required this.submit,
    this.operation = 'createMeal',
    this.targetId,
  });
  final Future<void> Function(String type, int? targetId, Map<String, dynamic>)
  submit;
  final String operation;
  final int? targetId;
  @override
  Future<Meal?> insertMeal(
    MealDraft draft, {
    RetrospectiveMealTiming? retrospective,
  }) => saveMeal(
    draft,
    automaticName: false,
    language: lang,
    retrospective: retrospective,
  );
  @override
  Future<Meal?> saveMeal(
    MealDraft draft, {
    required bool automaticName,
    required AppLocalizations language,
    RetrospectiveMealTiming? retrospective,
  }) async {
    if (!ApplicationPermissions.caregiver.canSubmitFamilyPlan(operation)) {
      throw StateError('Caregiver cannot edit an existing meal');
    }
    if (retrospective != null ||
        draft.purpose != MealPurpose.meal ||
        draft.status != 'planned') {
      throw StateError('Caregiver can only propose meal plans');
    }
    final now = DateTime.now();
    if ((draft.plannedDay != null &&
            !isUpcomingMealPlanDay(draft.plannedDay, now)) ||
        draft.category == null ||
        draft.name.trim().isEmpty ||
        draft.name.length > 120 ||
        (draft.notes?.length ?? 0) > 2000 ||
        (draft.plannedDay == null &&
            (!draft.plannedAt.isAfter(now) ||
                !draft.plannedAt.isBefore(
                  now.add(const Duration(days: 366)),
                ))) ||
        draft.mealIngredients.isEmpty ||
        draft.mealIngredients.length > 30) {
      throw ArgumentError(language.planningInvalidDraft);
    }
    final seen = <String>{};
    final ingredients = <Map<String, dynamic>>[];
    for (final item in draft.mealIngredients) {
      final id = item.ingredient.getIngredientIdOrNull();
      // A reviewed draft without any reference is a new child ingredient.
      final inline = id == null && item.catalogId == null
          ? familyIngredientDraftValues(item.ingredient)
          : null;
      if (!item.catalogReviewed ||
          (id == null &&
              inline == null &&
              (item.catalogId == null || item.catalogRevision == null))) {
        throw StateError('Review a canonical ingredient');
      }
      final factor =
          item.recordedGramsPerAmount ?? item.ingredientPortion.amount;
      if (!factor.isFinite || factor <= 0) {
        throw StateError('Missing portion conversion');
      }
      final grams = item.amount * factor;
      final identity = inline != null
          ? familyIngredientDraftIdentity(inline)
          : item.catalogId == null
          ? 'local:$id'
          : 'catalog:${item.catalogId}';
      if (!grams.isFinite ||
          grams <= 0 ||
          grams > 10000 ||
          !seen.add(identity)) {
        throw ArgumentError(language.planningInvalidDraft);
      }
      ingredients.add({
        'ingredientId': item.catalogId == null ? id : null,
        'catalogId': item.catalogId,
        'catalogRevision': item.catalogRevision,
        if (inline != null) 'ingredient': inline,
        'grams': grams,
      });
    }
    await submit(operation, targetId, {
      'name': draft.name,
      'category': draft.category?.name,
      'plannedAt': draft.plannedDay == null
          ? draft.plannedAt.millisecondsSinceEpoch
          : null,
      if (draft.plannedDay != null) 'plannedDay': draft.plannedDay,
      if (_futureCalendarDay(draft.plannedDay, now)) 'futureCalendarDay': true,
      'notes': draft.notes ?? '',
      'ingredients': ingredients,
    });
    return null;
  }

  @override
  Future<void> proposeMeal(Map<String, dynamic> values) =>
      submit('createMeal', null, {
        ...values,
        if (_futureCalendarDay(values['plannedDay'] as String?, DateTime.now()))
          'futureCalendarDay': true,
      });

  bool _futureCalendarDay(String? day, DateTime now) =>
      day != null &&
      day.compareTo(now.toLocal().toIso8601String().split('T').first) > 0;
  @override
  Future<void> moveActivity(int occurrenceId, DateTime start) => submit(
    'moveActivity',
    occurrenceId,
    {'startedAt': start.millisecondsSinceEpoch},
  );
  @override
  Future<int?> saveActivity(DashboardActivityAction action) async {
    final reference = {
      ...familyActivityReference(action.activity),
      if (action.schedule != null)
        'schedule': activityScheduleValues(
          action.schedule!,
          action.activity.durationMinutes,
        ),
    };
    final now = DateTime.now();
    final end = action.endedAt;
    if (!action.isScheduled) {
      if (end == null) {
        throw StateError('Caregiver cannot start an activity');
      }
      if (!end.isAfter(action.startedAt) ||
          end.isAfter(now) ||
          end.difference(action.startedAt).inMinutes > 1440) {
        throw ArgumentError('Invalid historical activity interval');
      }
      await submit('logActivity', null, {
        ...reference,
        'startedAt': action.startedAt.millisecondsSinceEpoch,
        'endedAt': end.millisecondsSinceEpoch,
      });
      return null;
    }
    final minutes = action.durationMinutes;
    if (end != null ||
        minutes == null ||
        minutes < 1 ||
        minutes > 1440 ||
        !action.startedAt.isAfter(now) ||
        !action.startedAt.isBefore(now.add(const Duration(days: 366)))) {
      throw ArgumentError(
        'A future start and a duration of 1–1440 minutes are required',
      );
    }
    await submit('planActivity', null, {
      ...reference,
      'startedAt': action.startedAt.millisecondsSinceEpoch,
      'durationMinutes': minutes,
    });
    return null;
  }
}
