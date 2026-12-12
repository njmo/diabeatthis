import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../core/domain/model/meal_plan_day.dart';
import '../../core/drift/database_impl.dart';
import '../../core/drift/mappers/activity_drift_mapper.dart';
import '../../core/drift/mappers/ingredient_drift_mapper.dart';
import '../../features/activity/data/drafts/activity_draft.dart';
import '../../features/activity/data/drafts/activity_schedule_draft.dart';
import '../../features/activity/data/mappers/activity_draft_mapper.dart';
import '../../features/activity/data/services/activity_schedule_service.dart';
import '../../features/ingredients/data/drafts/ingredient_draft_validation.dart';
import '../../features/ingredients/data/mappers/ingredient_draft_mapper.dart';
import '../../features/meals/data/providers/meal_ingredients_list_provider.dart';
import '../activity/activity_definition_edit_guard.dart';
import '../activity/activity_occurrence_preparation.dart';
import '../activity/insert_activity_session.dart';
import '../ingredient_catalog/catalog_ingredient.dart';
import '../ingredient_catalog/drift_selected_catalog_ingredient_store.dart';
import '../meal/drift_meal_write_port.dart';
import '../meal/meal_category.dart';
import '../meal/meal_write_port.dart';
import '../planning/activity_schedule_values.dart';
import '../planning/family_activity_reference.dart';
import '../planning/family_ingredient_draft_values.dart';
import 'family_plan_record_kind.dart';
import 'family_workflow_guard.dart';
import 'resolve_family_activity.dart';

class ApplyFamilyPlanUseCase {
  const ApplyFamilyPlanUseCase(this.db, {this.workflowGuard});
  final DatabaseImpl db;
  final FamilyWorkflowGuard? workflowGuard;

  Future<bool> monitored(
    Map<String, dynamic> plan, {
    List<Map<String, dynamic>> originalRows = const [],
    Set<int>? affectedOccurrenceIds,
  }) async {
    if (familyPlanChangesActivitySchedule(plan['type'])) {
      if ((plan['values'] as Map)['enabled'] == true) return false;
      final sessions =
          await (db.select(db.activityOccurrence)..where(
                (r) =>
                    r.scheduleId.equals(plan['targetId'] as int) &
                    r.startedAt.isBiggerThanValue(
                      clock.now().millisecondsSinceEpoch,
                    ),
              ))
              .get();
      final originals = originalRows
          .where(
            (r) =>
                r['kind'] == 'activityOccurrences' &&
                (r['payload'] as Map)['schedule_id'] == plan['targetId'] &&
                ((r['payload'] as Map)['started_at'] as int) >
                    clock.now().millisecondsSinceEpoch,
          )
          .map((r) => r['id'] as String)
          .toSet();
      final ids =
          affectedOccurrenceIds ??
          {...sessions.map((r) => r.id), ...originals.map(int.parse)};
      for (final id in ids) {
        if (await monitored({
          'type': 'skipActivity',
          'targetId': id,
        }, originalRows: originalRows)) {
          return true;
        }
      }
      return false;
    }
    if (plan['type'] == 'updateActivity') {
      final id = plan['targetId'] as int;
      final now = clock.now().millisecondsSinceEpoch;
      final logs = await (db.select(
        db.activityLog,
      )..where((r) => r.activityId.equals(id))).get();
      for (final log in logs) {
        if (workflowGuard?.contains('activity', log.id) == true ||
            await FamilyWorkflowGuard(db).persisted('activity', log.id)) {
          return true;
        }
        if (activityDefinitionLogBlocksEdit(log.startedAt, log.endedAt, now)) {
          return true;
        }
      }
      final occurrences = await (db.select(
        db.activityOccurrence,
      )..where((r) => r.activityId.equals(id))).get();
      if (occurrences.any(
        (r) => activityDefinitionOccurrenceBlocksEdit(
          startedAt: r.startedAt,
          status: r.status,
          targetRequestedAt: r.targetRequestedAt,
          now: now,
        ),
      )) {
        return true;
      }
      return false;
    }
    if (plan['type'] == 'startActivity') {
      if (workflowGuard?.blocked.containsKey('activity') == true) {
        throw StateError('An activity is already in progress');
      }
      return false;
    }
    if (plan['type'] == 'updateMeal') {
      final id = plan['targetId'] as int;
      return workflowGuard?.contains('meal', id) == true ||
          await FamilyWorkflowGuard(db).persisted('meal', id);
    }
    if ([
      'confirmActivity',
      'moveActivity',
      'skipActivity',
    ].contains(plan['type'])) {
      final row = await (db.select(
        db.activityOccurrence,
      )..where((r) => r.id.equals(plan['targetId'] as int))).getSingleOrNull();
      if (row != null &&
          activityOccurrencePreparationStarted(
            startedAt: row.startedAt,
            targetRequestedAt: row.targetRequestedAt,
            now: clock.now().millisecondsSinceEpoch,
          )) {
        return true;
      }
      final original =
          originalRows
                  .where(
                    (r) =>
                        r['kind'] == 'activityOccurrences' &&
                        r['id'] == '${plan['targetId']}',
                  )
                  .firstOrNull?['payload']
              as Map?;
      if (original != null &&
          activityOccurrencePreparationStarted(
            startedAt: original['started_at'] as int,
            targetRequestedAt: original['target_requested_at'] as int?,
            now: clock.now().millisecondsSinceEpoch,
          )) {
        return true;
      }
      final originalId = original?['activity_log_id'] as int?;
      if (originalId != null) {
        final log =
            originalRows
                    .where(
                      (r) =>
                          r['kind'] == 'activityLogs' &&
                          r['id'] == '$originalId',
                    )
                    .firstOrNull?['payload']
                as Map?;
        if (log != null &&
            ((log['started_at'] as int) <= clock.now().millisecondsSinceEpoch ||
                log['ended_at'] != null)) {
          return true;
        }
        if (workflowGuard?.contains('activity', originalId) == true ||
            await FamilyWorkflowGuard(db).persisted('activity', originalId)) {
          return true;
        }
      }
      if (row?.activityLogId != null) {
        final log = await db.activityDao.getActivityLogByIdOrNull(
          row!.activityLogId!,
        );
        if (log != null &&
            (log.startedAt <= clock.now().millisecondsSinceEpoch ||
                log.endedAt != null)) {
          return true;
        }
      }
      final log = row?.activityLogId;
      return log != null &&
          (workflowGuard?.contains('activity', log) == true ||
              await FamilyWorkflowGuard(db).persisted('activity', log));
    }
    return false;
  }

  Future<void> applyInlineSchedule(
    ActivityScheduleService service,
    int activityId,
    Map values,
  ) async {
    if (values['schedule'] == null) return;
    final (draft, duration) = _readActivityScheduleEdit(values['schedule']);
    await service.save(
      activityId: activityId,
      weekdays: draft.weekdays,
      startMinute: draft.startMinute,
      durationMinutes: duration,
      mode: draft.confirmationMode,
      previousDayMinute: draft.previousDayMinute,
      validFrom: draft.validFrom,
      validUntil: draft.validUntil,
    );
  }

  Future<void> _replaceQuickTreatmentItems(List items) async {
    if (items.length > 6) throw ArgumentError('Too many treatment shortcuts');
    final existing = await db.select(db.quickLowTreatmentItem).get();
    final retained = <int>{};
    for (final (index, raw) in items.indexed) {
      final item = raw as Map;
      final id = item['id'] as int?;
      final ingredientId = item['ingredientId'] as int;
      final portionId = item['portionId'] as int?;
      final name = item['name'];
      final amount = item['amount'];
      if (name is! String ||
          name.trim().isEmpty ||
          name.length > 60 ||
          amount is! num ||
          !amount.isFinite ||
          amount <= 0 ||
          amount > 10000) {
        throw ArgumentError('Invalid treatment shortcut');
      }
      final ingredient = await (db.select(
        db.ingredient,
      )..where((row) => row.id.equals(ingredientId))).getSingleOrNull();
      if (ingredient == null) throw StateError('Shortcut ingredient missing');
      if (portionId == null &&
          ingredient.isReference != 1 &&
          !existing.any(
            (row) =>
                row.id == id &&
                row.ingredientId == ingredientId &&
                row.portionId == null,
          )) {
        throw StateError('Shortcut requires a portion');
      }
      if (portionId != null) {
        final link =
            await (db.select(db.ingredientPortions)..where(
                  (row) =>
                      row.ingredientId.equals(ingredientId) &
                      row.portionId.equals(portionId),
                ))
                .getSingleOrNull();
        if (link == null ||
            !link.gramsPerPortion.isFinite ||
            link.gramsPerPortion <= 0) {
          throw StateError('Shortcut portion has no weight');
        }
      }
      final shortcut = QuickLowTreatmentItemCompanion.insert(
        ingredientId: ingredientId,
        portionId: Value(portionId),
        name: name,
        amount: amount.toDouble(),
        sortOrder: Value(index + 1),
      );
      if (id == null) {
        await db.into(db.quickLowTreatmentItem).insert(shortcut);
      } else {
        if (!existing.any((row) => row.id == id) || !retained.add(id)) {
          throw StateError('Shortcut changed');
        }
        await db.quickLowTreatmentItemDao.updateQuickLowTreatmentItem(
          id,
          shortcut,
        );
      }
    }
    for (final row in existing.where((row) => !retained.contains(row.id))) {
      await db.quickLowTreatmentItemDao.deleteQuickLowTreatmentItem(row.id);
    }
  }

  Future<int> _resolveMealIngredient(
    Map item,
    Map<String, CatalogIngredient> catalogIngredients,
  ) async {
    final localId = item['ingredientId'] as int?;
    final catalogId = item['catalogId'] as String?;
    final catalogRevision = item['catalogRevision'];
    final inline = item['ingredient'];
    if (inline != null) {
      if (localId != null ||
          catalogId != null ||
          catalogRevision != null ||
          inline is! Map ||
          !inline.keys.every(familyIngredientDraftKeys.contains)) {
        throw ArgumentError('Invalid new ingredient in meal');
      }
      final draft = familyIngredientDraftFromValues(inline);
      return (await db.createIngredient(
        familyIngredientDraftFromValues(familyIngredientDraftValues(draft)),
      )).id;
    }
    if (localId != null) {
      if (localId <= 0 || catalogId != null || catalogRevision != null) {
        throw ArgumentError('Invalid local meal ingredient');
      }
      return localId;
    }
    final catalog = catalogIngredients[catalogId];
    if (catalog == null || catalog.revision != catalogRevision) {
      throw ArgumentError('Meal ingredient catalog revision changed');
    }
    return DriftSelectedCatalogIngredientStore(db).mirror(catalog);
  }

  Future<int?> applyDomainPlan(
    Map<String, dynamic> plan,
    Map<String, CatalogIngredient> catalogIngredients,
  ) async {
    final v = plan['values'] as Map;
    final type = plan['type'];
    if (type == 'replaceQuickTreatmentItems') {
      await _replaceQuickTreatmentItems(v['items'] as List);
      return null;
    }
    final now = clock.now().millisecondsSinceEpoch;
    final service = ActivityScheduleService(db);
    if (familyPlanChangesActivitySchedule(type)) {
      if ((v['effectiveFrom'] as int) > now) {
        throw StateError('Schedule cutoff is ahead of child clock');
      }
      final rule = await (db.select(
        db.activitySchedule,
      )..where((r) => r.id.equals(plan['targetId'] as int))).getSingle();
      if (type == 'updateActivitySchedule') {
        final (schedule, duration) = _readActivityScheduleEdit(v['schedule']);
        await service.update(
          rule.id,
          weekdays: schedule.weekdays,
          startMinute: schedule.startMinute,
          durationMinutes: duration,
          mode: schedule.confirmationMode,
          previousDayMinute: schedule.previousDayMinute,
          validFrom: schedule.validFrom,
          validUntil: schedule.validUntil,
        );
      } else {
        await service.setEnabled(rule, v['enabled'] as bool);
      }
      return rule.id;
    }
    if ([
      'createActivity',
      'updateActivity',
      'createActivitySchedule',
    ].contains(type)) {
      if (type == 'createActivitySchedule' && v['schedule'] == null) {
        throw ArgumentError('Missing activity schedule');
      }
      final target = plan['targetId'] as int?;
      int activityId;
      if (type == 'createActivity') {
        activityId = await resolveFamilyActivity(db, {
          'activityId': null,
          'activity': v['activity'],
        });
      } else {
        if (target == null ||
            (await (db.select(
                  db.activity,
                )..where((r) => r.id.equals(target))).getSingleOrNull()) ==
                null) {
          throw StateError('Activity missing');
        }
        activityId = target;
        if (type == 'updateActivity') {
          final a = v['activity'] as Map;
          final draft = ActivityDraft.existing(
            id: target,
            name: a['name'] as String,
            percentagePre: a['percentagePre'] as int,
            percentagePost: a['percentagePost'] as int,
            durationMinutes: a['durationMinutes'] as int?,
          );
          validateFamilyActivityDefinition(draft);
          await db.activityDao.updateActivity(draft.toDomain().toCompanion());
        }
      }
      if (v['schedule'] != null) {
        final (schedule, duration) = _readActivityScheduleEdit(v['schedule']);
        final scheduleId = await service.save(
          activityId: activityId,
          weekdays: schedule.weekdays,
          startMinute: schedule.startMinute,
          durationMinutes: duration,
          mode: schedule.confirmationMode,
          previousDayMinute: schedule.previousDayMinute,
          validFrom: schedule.validFrom,
          validUntil: schedule.validUntil,
        );
        if (type == 'createActivitySchedule') return scheduleId;
      }
      return activityId;
    }
    if (type == 'createMeal' || type == 'updateMeal') {
      final name = v['name'];
      final notes = v['notes'];
      final ingredients = v['ingredients'];
      if (name is! String ||
          name.trim().isEmpty ||
          name.length > 120 ||
          notes is! String ||
          notes.length > 2000 ||
          ingredients is! List ||
          ingredients.isEmpty ||
          ingredients.length > 30) {
        throw ArgumentError('Invalid planned meal');
      }
      final plannedAt = v['plannedAt'] as int?;
      final plannedDay = v['plannedDay'] as String?;
      if ((plannedAt == null
          ? !isUpcomingMealPlanDay(
              plannedDay,
              DateTime.fromMillisecondsSinceEpoch(now),
            )
          : plannedAt <= now ||
                plannedAt >= now + const Duration(days: 366).inMilliseconds ||
                plannedDay != null)) {
        throw ArgumentError('Meal time expired');
      }
      final mealWriter = DriftMealWritePort(db);
      final category = MealCategory.fromStorage(v['category'] as String);
      if (category == null) throw ArgumentError('Invalid meal category');
      final plannedTime = plannedAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(plannedAt);
      int id;
      if (type == 'updateMeal') {
        id = plan['targetId'] as int;
        final row = await db.mealDao.getMealById(id);
        if (row == null || row.status != 'planned' || row.purpose != 'meal') {
          throw StateError('Meal is no longer editable');
        }
        await mealWriter.update(
          id,
          MealUpdate(
            category: MealField(category),
            name: name,
            notes: MealField(notes),
            plannedAt: MealField(plannedTime),
            plannedDay: MealField(plannedDay),
          ),
        );
        await (db.delete(
          db.mealIngredients,
        )..where((r) => r.mealId.equals(id))).go();
        await (db.delete(
          db.mealSnapshot,
        )..where((r) => r.mealId.equals(id))).go();
      } else {
        final meal = await mealWriter.create(
          MealCreation(
            category: category,
            name: name,
            plannedAt: plannedTime,
            plannedDay: plannedDay,
            notes: notes,
          ),
        );
        id = meal.id;
      }
      for (final item in ingredients) {
        final ingredientId = await _resolveMealIngredient(
          item as Map,
          catalogIngredients,
        );
        final ingredient = await (db.select(
          db.ingredient,
        )..where((r) => r.id.equals(ingredientId))).getSingle();
        final draft = ingredient.toDomain().toDraft();
        draft.validateMacroRanges();
        if (!draft.hasEnergyMacros) {
          throw ArgumentError('Ingredient has no energy macros');
        }
        final grams = (item['grams'] as num).toDouble();
        if (!grams.isFinite || grams <= 0 || grams > 10000) {
          throw ArgumentError('Invalid amount');
        }
        // Reference ingredients use a 100 g unit; custom ingredients use grams.
        final unit = ingredient.isReference == 1 ? 100.0 : 1.0;
        await db.mealIngredientsDao.add(
          MealIngredientsCompanion.insert(
            mealId: id,
            ingredientId: ingredient.id,
            quantityConfidence: 1,
            amount: Value(grams / unit),
            gramsPerPortionUsed: Value(unit),
          ),
        );
      }
      final totals = await db.ingredientDao.totalsForMeal(id);
      if (totals == null) throw StateError('Meal has no nutrition');
      final macros = macronutrientsFromSummary(totals);
      if (macros.netCarbsTotal <= 0 && macros.extendedCarbsTotal <= 0) {
        throw ArgumentError('Meal has no actionable carbohydrates');
      }
      return id;
    }
    if (const {
      'startActivity',
      'logActivity',
      'recordActivityHistory',
    }.contains(type)) {
      final start = v['startedAt'];
      final end = v['endedAt'];
      final immediate = type == 'startActivity';
      if (start is! int ||
          start <= 0 ||
          (!immediate &&
              (end is! int ||
                  end <= start ||
                  end > now ||
                  end - start > const Duration(days: 1).inMilliseconds))) {
        throw ArgumentError('Invalid activity interval');
      }
      final requested = DateTime.fromMillisecondsSinceEpoch(start);
      if (type == 'recordActivityHistory') {
        final occurrenceId = plan['targetId'] as int;
        final saved = await service.recordOccurrenceHistory(
          occurrenceId,
          saveActivity: (occurrence) async => (await insertActivitySession(
            db,
            activityId: occurrence.activityId,
            start: requested,
            end: DateTime.fromMillisecondsSinceEpoch(end as int),
          )).id,
        );
        if (!saved) {
          throw const FormatException(
            'Activity occurrence is no longer eligible',
          );
        }
        return occurrenceId;
      }
      if (immediate &&
          (clock.now().difference(requested).inMinutes >= 5 ||
              requested.isAfter(
                clock.now().add(const Duration(seconds: 30)),
              ))) {
        throw StateError('Activity start request expired');
      }
      if (immediate && workflowGuard?.blocked.containsKey('activity') == true) {
        throw StateError('An activity is already in progress');
      }
      final activityId = await resolveFamilyActivity(db, v);
      await applyInlineSchedule(service, activityId, v);
      final row = await insertActivitySession(
        db,
        activityId: activityId,
        start: immediate ? clock.now() : requested,
        end: immediate ? null : DateTime.fromMillisecondsSinceEpoch(end as int),
      );
      if (immediate && workflowGuard?.blocked.containsKey('activity') == true) {
        throw StateError('An activity is already in progress');
      }
      return row.id;
    }
    if (type == 'planActivity') {
      final start = v['startedAt'];
      final duration = v['durationMinutes'];
      if (start is! int ||
          start <= 0 ||
          start >= now + const Duration(days: 366).inMilliseconds ||
          duration is! int ||
          duration < 1 ||
          duration > 1440) {
        throw ArgumentError('Invalid planned activity interval');
      }
      final activityId = await resolveFamilyActivity(db, v);
      await applyInlineSchedule(service, activityId, v);
      final row = await service.planOnce(
        activityId: activityId,
        start: DateTime.fromMillisecondsSinceEpoch(start),
        durationMinutes: duration,
      );
      return row.id;
    }
    final id = plan['targetId'] as int;
    if (type == 'skipActivity') {
      final row = await (db.select(
        db.activityOccurrence,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (row == null ||
          !['pending', 'planned'].contains(row.status) ||
          row.startedAt <= now) {
        throw StateError('Activity no longer eligible');
      }
      if (!await service.changeOccurrence(id, ActivityOccurrenceChange.skip)) {
        throw StateError('Activity no longer eligible');
      }
      return id;
    }
    if (type == 'confirmActivity') {
      if (!await service.changeOccurrence(
        id,
        ActivityOccurrenceChange.confirm,
      )) {
        throw StateError('Activity no longer eligible');
      }
      return id;
    }
    if (type == 'moveActivity') {
      final start = v['startedAt'];
      if (start is! int ||
          start <= now ||
          start >= now + const Duration(days: 366).inMilliseconds) {
        throw ArgumentError('Invalid activity start');
      }
      await service.changeOccurrence(
        id,
        ActivityOccurrenceChange.move,
        start: DateTime.fromMillisecondsSinceEpoch(start),
      );
      return id;
    }
    throw ArgumentError('Unsupported family operation');
  }

  (ActivityScheduleDraft, int?) _readActivityScheduleEdit(Object? raw) {
    if (raw is! Map) throw ArgumentError('Invalid activity schedule');
    try {
      final schedule = activityScheduleFromValues(raw);
      final duration = raw['durationMinutes'] as int?;
      if (!activityScheduleIsValid(
        schedule,
        duration: duration,
        maximumDuration: 1440,
        cloud: true,
      )) {
        throw ArgumentError('Invalid activity schedule');
      }
      return (schedule, duration);
    } on TypeError {
      throw ArgumentError('Invalid activity schedule');
    }
  }
}
