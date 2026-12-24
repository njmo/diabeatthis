import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

import '../../common/drift/database_open_tracker.dart';
import '../../common/drift/mirrored_statement_table.dart';
import '../../common/ingredient_catalog/drift_local_ingredient_search_repository.dart';
import '../../common/ingredient_catalog/ingredient_search_item.dart';
import '../../common/meal/drift_meal_write_port.dart';
import '../../common/meal_advisor/remote/meal_decision_edit_lock.dart';
import '../../common/meal_advisor/remote/scheduled_meal_decision_journal.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../../features/ingredients/data/persistence/insert_ingredient_draft.dart';
import '../domain/database.dart';
import '../domain/model/ingredient.dart' as ingredients;
import '../domain/model/meal.dart' as domain;
import 'dao/activity_dao.dart';
import 'dao/ingredient_dao.dart';
import 'dao/local_mirror_dao.dart';
import 'dao/low_treatment_context_dao.dart';
import 'dao/meal_advisor_result_dao.dart';
import 'dao/meal_dao.dart';
import 'dao/meal_ingredients_dao.dart';
import 'dao/meal_template_dao.dart';
import 'dao/meal_template_ingredients_dao.dart';
import 'dao/meal_wizard_link_dao.dart';
import 'dao/portion_dao.dart';
import 'dao/quick_low_treatment_item_dao.dart';
import 'family_sync/install_family_mirror_schema.dart';
import 'family_sync/install_family_treatment_journal.dart';
import 'family_sync/install_typed_family_mirror.dart';
import 'mappers/meal_drift_mapper.dart';
import 'migrations/install_sync_flags.dart';
import 'migrations/migrate_activity_rescheduling.dart';
import 'migrations/migrate_activity_summary.dart';
import 'migrations/migrate_ingredient_origin.dart';
import 'migrations/migrate_meal_add_on_bolus_context.dart';
import 'migrations/migrate_meal_completion_decision.dart';
import 'migrations/migrate_meal_consumption_confirmation.dart';
import 'migrations/migrate_meal_nutrition_confidence.dart';
import 'migrations/migrate_optional_activity_duration.dart';
import 'migrations/migrate_stress_events.dart';
import 'migrations/migrate_temp_target_operations.dart';
import 'migrations/migrate_typed_low_treatments.dart';
import 'migrations/migrate_wizard_identity.dart';
import 'migrations/rebuild_table.dart';
import 'seed/seed_standard_portions.dart';

part 'database_impl.g.dart';

@DriftDatabase(
  include: {'schemas/schema.drift'},
  daos: [
    IngredientDao,
    PortionDao,
    MealDao,
    MealWizardLinkDao,
    MealAdvisorResultDao,
    LocalMirrorDao,
    ActivityDao,
    MealTemplateDao,
    MealIngredientsDao,
    MealTemplateIngredientsDao,
    LowTreatmentContextDao,
    QuickLowTreatmentItemDao,
  ],
)
class DatabaseImpl extends _$DatabaseImpl implements Database, MealWriter {
  @override
  Future<void> cancelMirroringQueue() async {}

  @override
  Future<List<IngredientSearchItem>> searchIngredients(
    String query, {
    int limit = 20,
  }) => DriftLocalIngredientSearchRepository(this).search(query, limit: limit);

  @override
  Future<ingredients.Ingredient> createIngredient(IngredientDraft draft) =>
      insertIngredientDraft(this, draft);

  @override
  Stream<List<domain.Meal>> watchMeals() =>
      allMeals().watch().map((rows) => rows.toDomainList());

  @override
  Stream<List<domain.Meal>> watchMealsForToday() =>
      mealDao.getAllMealForToday().map((rows) => rows.toDomainList());

  @override
  Stream<List<domain.Meal>> watchPlannedMealsForDay(DateTime day) => mealDao
      .getAllPlannedMealForToday(asOf: day)
      .map((rows) => rows.toDomainList());

  @override
  Stream<List<domain.Meal>> watchMealHistory() =>
      mealDao.getAllMeals().map((rows) => rows.toDomainList());

  @override
  Future<domain.Meal?> findMeal(int id) async =>
      (await mealDao.getMealById(id))?.toDomain();

  @override
  Future<domain.Meal?> findMealForMonitoring(DateTime now) async =>
      (await mealDao.getMealForMonitoring(now))?.toDomain();

  @override
  Future<void> setMealStatus(int id, String status) async {
    await DriftMealWritePort(this).tryUpdateMealStatus(id, status);
  }

  @override
  Future<void> deleteMeal(int id) async {
    await DriftMealWritePort(this).delete(id);
  }

  /// The app-owned connection includes defaults. Injected databases remain
  /// isolated for backups, migrations and other temporary database workflows.
  DatabaseImpl([QueryExecutor? executor])
    : this._tracked(
        executor ?? _openConnection(),
        DatabaseOpenTracker(),
        executor == null,
      );

  DatabaseImpl.withStandardPortions(QueryExecutor executor)
    : this._tracked(executor, DatabaseOpenTracker(), true);

  DatabaseImpl._tracked(
    QueryExecutor executor,
    DatabaseOpenTracker tracker,
    this._includeStandardPortions,
  ) : _openTracker = tracker,
      super(
        // The connection overload also retains shared stream invalidations.
        executor is DatabaseConnection
            ? executor.interceptWith(tracker)
            : executor.interceptWith(tracker),
      );

  @override
  int get schemaVersion => 60;

  final DatabaseOpenTracker _openTracker;
  final bool _includeStandardPortions;

  /// Optional workflow persistence must not initialize an unavailable lazy DB.
  bool get hasOpened => _openTracker.hasOpened;

  static QueryExecutor _openConnection() {
    return driftDatabase(
      name: 'my_database',
      native: const DriftNativeOptions(
        shareAcrossIsolates: true,
        databaseDirectory: getApplicationSupportDirectory,
      ),
    );
  }

  @override
  Future<void> customStatement(String statement, [List<dynamic>? args]) async {
    await super.customStatement(statement, args);
    final table = mirroredStatementTable(statement);
    if (table != null) notifyUpdates({TableUpdate(table)});
  }

  /// Restore recorded conversions verbatim, including explicitly unknown legacy
  /// values. Live inserts capture the current mapping; backup restoration must not.
  Future<void> withRecordedPortionConversionsPreserved(
    Future<void> Function() restore,
  ) => withRecordedFactsPreserved(restore);

  Future<void> withRecordedFactsPreserved(Future<void> Function() restore) =>
      transaction(() async {
        await restore();
        await customStatement(backfillLocalIngredientOrigins);
        final violations = await customSelect('PRAGMA foreign_key_check').get();
        if (violations.isNotEmpty) {
          throw StateError('Backup contains invalid database references');
        }
      });

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
    },
    onUpgrade: (m, from, to) async {
      if (from < 43) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'low_treatment_upload'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(lowTreatmentUpload);
      }
      if (from < 42) await migrateActivitySummary(this, m);
      if (from < 41) {
        final columns = await customSelect('PRAGMA table_info(meal)').get();
        if (!columns.any((row) => row.read<String>('name') == 'category')) {
          await m.addColumn(meal, meal.category);
        }
      }
      if (from < 40) {
        await migrateMealCompletionDecision(this, m);
      }
      if (from < 39) {
        await migrateMealAddOnBolusContext(this, m);
      }
      if (from < 38) {
        await migrateMealConsumptionConfirmation(this, m);
      }
      if (from < 37) {
        final columns = await customSelect(
          'PRAGMA table_info(ingredient)',
        ).get();
        if (!columns.any(
          (row) => row.read<String>('name') == 'icon_asset_path',
        )) {
          await m.addColumn(ingredient, ingredient.iconAssetPath);
        }
      }
      if (from < 33) {
        await m.createTable(activitySchedule);
        await m.createTable(activityOccurrence);
        await customStatement('DROP INDEX IF EXISTS uq_only_one_open_session');
      }
      if (from < 32) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'accepted_meal_ai'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(acceptedMealAi);
      }
      if (from < 31) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'low_treatment_handoff'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(lowTreatmentHandoff);
      }
      if (from < 30) {
        final columns = await customSelect(
          'PRAGMA table_info(device_status)',
        ).get();
        if (!columns.any((row) => row.read<String>('name') == 'suggested_at')) {
          await m.addColumn(deviceStatus, deviceStatus.suggestedAt);
        }
      }
      if (from < 29) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'accepted_day_ai'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(acceptedDayAi);
      }
      if (from < 28) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'accepted_day_summary'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(acceptedDaySummary);
      }
      if (from < 27) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'low_treatment_review'",
        ).getSingleOrNull();
        if (existing == null) await m.createTable(lowTreatmentReview);
      }
      if (from < 25) {
        await migrateWizardIdentity(this, m);
      }
      if (from < 26) {
        final columns = await customSelect(
          'PRAGMA table_info(meal_wizard_link)',
        ).get();
        if (!columns.any((row) => row.read<String>('name') == 'dismissed')) {
          await m.addColumn(mealWizardLink, mealWizardLink.dismissed);
        }
      }
      if (from < 24) {
        await m.addColumn(deviceStatus, deviceStatus.basalObservedAt);
        await m.addColumn(deviceStatus, deviceStatus.tempBasalAbsoluteRate);
        await m.addColumn(deviceStatus, deviceStatus.tempBasalStartedAt);
        await m.addColumn(deviceStatus, deviceStatus.enactedBasalRate);
        await m.addColumn(deviceStatus, deviceStatus.enactedBasalAt);
        await m.addColumn(
          deviceStatus,
          deviceStatus.enactedBasalDurationMinutes,
        );
        await m.addColumn(deviceStatus, deviceStatus.enactedBasalReceived);
      }
      if (from < 19 || (from >= 20 && from < 23)) {
        await rebuildTable(this, m, mealAdvisorResult);
      }
      if (from < 22) {
        await m.addColumn(deviceStatus, deviceStatus.aapsPredictionsJson);
      }
      if (from < 21) {
        await m.addColumn(deviceStatus, deviceStatus.insulinActivityAt);
      }
      if (from < 9) {
        await m.addColumn(meal, meal.purpose);
        await m.createTable(lowTreatmentContext);
      }
      if (from < 10) {
        await m.createTable(quickLowTreatmentItem);
      }
      if (from < 12) {
        // Before version 9 the table was just created with this column.
        await addColumnIfMissing(
          this,
          m,
          lowTreatmentContext,
          lowTreatmentContext.relatedActivityLogId,
        );
      }
      if (from < 13) {
        await rebuildTable(
          this,
          m,
          ingredient,
          newColumns: [ingredient.carbsLabelMode],
        );
      }
      if (from < 14) {
        // Before version 13 the rebuild above already added this column.
        await addColumnIfMissing(this, m, ingredient, ingredient.barcode);
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS ingredient_barcode_unique ON ingredient(barcode) WHERE barcode IS NOT NULL',
        );
      }
      if (from < 16) {
        await migrateStressEvents(this, m);
      }
      if (from < 17) {
        await rebuildTable(
          this,
          m,
          glucoseReading,
          newColumns: [
            glucoseReading.type,
            glucoseReading.measurementId,
            glucoseReading.notes,
          ],
        );
      }
      if (from < 34) {
        await migrateTypedLowTreatments(this, m);
      }
      if (from < 35) {
        await migrateOptionalActivityDuration(this, m);
      }
      if (from < 36) {
        await migrateTempTargetOperations(this, m);
      }
      if (from < 44) {
        final columns = await customSelect(
          'PRAGMA table_info(low_treatment_context)',
        ).get();
        if (!columns.any(
          (row) => row.read<String>('name') == 'recorded_carbs',
        )) {
          await m.addColumn(
            lowTreatmentContext,
            lowTreatmentContext.recordedCarbs,
          );
        }
      }
      if (from < 45) {
        final snapshotColumns = await customSelect(
          'PRAGMA table_info(meal_snapshot)',
        ).get();
        if (!snapshotColumns.any(
          (row) => row.read<String>('name') == 'calculated_at',
        )) {
          await m.addColumn(mealSnapshot, mealSnapshot.calculatedAt);
        }
        await customStatement(
          'UPDATE meal_snapshot SET calculated_at = created_at WHERE calculated_at IS NULL AND updated_at = created_at',
        );
        final ingredientColumns = await customSelect(
          'PRAGMA table_info(meal_ingredients)',
        ).get();
        if (!ingredientColumns.any(
          (row) => row.read<String>('name') == 'grams_per_portion_used',
        )) {
          await m.addColumn(
            mealIngredients,
            mealIngredients.gramsPerPortionUsed,
          );
        }
        // Legacy conversions are intentionally left unknown; current mappings
        // cannot establish the conversion used by an already recorded meal.
        await customStatement(
          'DROP TRIGGER IF EXISTS meal_ingredients_summary_set_updated_at',
        );
      }
      if (from < 46) {
        await migrateIngredientOrigin(this);
      }
      if (from < 47) {
        await migrateMealNutritionConfidence(this);
      }
      if (from < 49) {
        await migrateActivityRescheduling(this, m);
      }
      if (from < 50) {
        final receiptTable = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'family_meal_decision_receipts'",
        ).get();
        if (receiptTable.isEmpty) {
          await m.createTable(familyMealDecisionReceipts);
        }
        final columns = await customSelect(
          'PRAGMA table_info(meal_advisor_result)',
        ).get();
        if (!columns.any(
          (row) => row.read<String>('name') == 'advice_source',
        )) {
          await m.addColumn(mealAdvisorResult, mealAdvisorResult.adviceSource);
        }
        if (!columns.any(
          (row) => row.read<String>('name') == 'caregiver_uid',
        )) {
          await m.addColumn(mealAdvisorResult, mealAdvisorResult.caregiverUid);
        }
        if (!columns.any(
          (row) => row.read<String>('name') == 'caregiver_request_id',
        )) {
          await m.addColumn(
            mealAdvisorResult,
            mealAdvisorResult.caregiverRequestId,
          );
        }
      }
      // The earlier local debug build used version 51 for the meal change.
      final mealColumns = await customSelect('PRAGMA table_info(meal)').get();
      final hasPlannedDay = mealColumns.any(
        (row) => row.read<String>('name') == 'planned_day',
      );
      if (from < 51 || (from == 51 && hasPlannedDay)) {
        await rebuildTable(this, m, lowTreatmentContext);
      }
      final hasTreatmentSurplus = mealColumns.any(
        (row) => row.read<String>('name') == 'treatment_surplus',
      );
      if (from < 52 && !hasPlannedDay) {
        await customStatement('DELETE FROM meal_decision_edit_lock');
        await customStatement('PRAGMA foreign_keys = OFF');
        await transaction(() async {
          for (final event in ['insert', 'update', 'delete']) {
            await customStatement(
              'DROP TRIGGER IF EXISTS family_sync_meal_$event',
            );
          }
          // Drift preserves the meal indexes, data and status history triggers.
          await rebuildTable(
            this,
            m,
            meal,
            newColumns: [
              meal.plannedDay,
              if (!hasTreatmentSurplus) meal.treatmentSurplus,
            ],
          );
        });
      } else if (from < 53 && !hasTreatmentSurplus) {
        await m.addColumn(meal, meal.treatmentSurplus);
      }
      if (from < 56) {
        final columns = await customSelect('PRAGMA table_info(meal)').get();
        if (!columns.any(
          (row) => row.read<String>('name') == 'skipped_extended_carbs',
        )) {
          await m.addColumn(meal, meal.skippedExtendedCarbs);
        }
      }
      if (from < 57) {
        final existing = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'meal_extended_carb_link'",
        ).getSingleOrNull();
        if (existing == null) {
          await m.createTable(mealExtendedCarbLink);
          await m.createIndex(idxMealExtendedCarbLinkMeal);
        }
      }
      if (from < 58) {
        final columns = await customSelect('PRAGMA table_info(meal)').get();
        if (!columns.any(
          (row) =>
              row.read<String>('name') == 'skipped_extended_carbs_request_at',
        )) {
          await m.addColumn(meal, meal.skippedExtendedCarbsRequestAt);
        }
      }
      if (from < 59) {
        final columns = await customSelect(
          'PRAGMA table_info(meal_extended_carb_link)',
        ).get();
        if (!columns.any((row) => row.read<String>('name') == 'manual')) {
          await m.addColumn(mealExtendedCarbLink, mealExtendedCarbLink.manual);
        }
      }
      if (from < 60) {
        final columns = await customSelect(
          'PRAGMA table_info(extended_carb)',
        ).get();
        final names = columns.map((row) => row.read<String>('name')).toSet();
        if (!names.contains('is_valid')) {
          await m.addColumn(extendedCarb, extendedCarb.isValid);
        }
        if (!names.contains('modified_at')) {
          await m.addColumn(extendedCarb, extendedCarb.modifiedAt);
        }
      }
      if (from < 54) {
        // Some installations already have the column from a fresh schema.
        final columns = await customSelect(
          'PRAGMA table_info(bolus_wizard)',
        ).get();
        if (!columns.any(
          (row) => row.read<String>('name') == 'carbohydrate_component',
        )) {
          await m.addColumn(bolusWizard, bolusWizard.carbohydrateComponent);
        }
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      for (final trigger in [
        'meal_status_changed',
        'ingredient_nutrition_changed',
        'activity_any_change_marks_unsynced',
        'activity_log_set_updated_at',
        'activity_log_any_change_marks_unsynced',
        'meal_ingredients_capture_portion',
        'meal_snapshot_set_updated_at',
        'meal_snapshot_any_change_marks_unsynced',
        'ingredient_any_change_marks_unsynced',
        'ingredient_catalog_facts_immutable',
        'ingredient_origin_default_local',
        'ingredient_origin_protect_delete',
        'ingredient_origin_protect_finalized',
        'ingredient_set_updated_at',
        'meal_template_only_favorite_update',
        'remove_local_only_wizard_links',
        'temp_target_operation_activity_deleted',
        'temp_target_operation_activity_ended',
        'ingredient_portions_any_change_marks_unsynced',
        'low_treatment_context_any_change_marks_unsynced',
        'low_treatment_context_set_updated_at',
        'meal_advisor_result_any_change_marks_unsynced',
        'meal_advisor_result_set_updated_at',
        'meal_any_change_marks_unsynced',
        'meal_ingredients_any_change_marks_unsynced',
        'meal_ingredients_summary_set_updated_at',
        'meal_set_updated_at',
        'quick_low_treatment_item_any_change_marks_unsynced',
        'quick_low_treatment_item_set_updated_at',
      ]) {
        await customStatement('DROP TRIGGER IF EXISTS $trigger');
      }
      if (_includeStandardPortions) await seedStandardPortions(this);
      await installFamilyMirrorSchema(this);
      await installFamilyTreatmentJournal(this);
      await installScheduledMealDecisionJournal(this);
      await MealDecisionEditLock(this).install();
      await installSyncFlags(this);
      await installTypedFamilyMirror(this);
      if (details.versionBefore != null && details.versionBefore! < 55) {
        await customStatement('DELETE FROM typed_family_mirror_generation');
      }
    },
  );

  Future<void> deleteEverything() async {
    await customStatement('PRAGMA foreign_keys = OFF');
    try {
      await transaction(() async {
        for (final table in allTables) {
          await delete(table).go();
        }
      });
    } finally {
      await customStatement('PRAGMA foreign_keys = ON');
    }
  }
}
