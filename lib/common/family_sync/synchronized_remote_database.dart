import 'dart:async';

import '../../core/data_sources/firestore/decode_family_mirror_meal.dart';
import '../../core/domain/database.dart';
import '../../core/domain/model/ingredient.dart';
import '../../core/domain/model/meal.dart';
import '../../core/domain/model/meal_status_flow.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../ingredient_catalog/ingredient_search_item.dart';
import '../planning/family_ingredient_draft_values.dart';
import 'create_caregiver_ingredient_use_case.dart';
import 'family_access_scope.dart';
import 'family_ingredient_search_repository.dart';

/// The caregiver's primary adapter. Reads use the scoped Firestore projection.
/// Creation completes after the child's Drift ID is visible on the document.
final class SynchronizedRemoteDatabase
    implements Database, FamilyMealCreator, IngredientCreationAvailability {
  const SynchronizedRemoteDatabase(
    this.scope,
    this._creator, {
    this.watchPublishedDashboardMeals,
    this.readPublishedIngredientCatalog,
  });
  final FamilyAccessScope scope;
  final CreateCaregiverIngredientUseCase? _creator;
  final Stream<List<Meal>> Function(DateTime day)? watchPublishedDashboardMeals;
  final Future<List<Map<String, dynamic>>> Function()?
  readPublishedIngredientCatalog;

  @override
  Future<void> cancelMirroringQueue() async {}

  @override
  bool get canCreateIngredient => _creator != null && scope.isCurrent;

  @override
  Future<int> createFamilyMeal(Map<String, Object?> values) async {
    scope.requireCurrent();
    final creator = _creator;
    if (creator == null) throw StateError('Meal creation unavailable');
    final id = await creator.createMeal(scope, values);
    scope.requireCurrent(complete: false);
    return id;
  }

  @override
  Future<Ingredient> createIngredient(IngredientDraft draft) async {
    scope.requireCurrent();
    final creator = _creator;
    if (creator == null) throw StateError('Ingredient creation unavailable');
    final normalized = familyIngredientDraftFromValues(
      familyIngredientDraftValues(draft),
    );
    final id = await creator(scope, normalized);
    // The acknowledged record can trigger a mirror refresh before this future
    // settles. Scope identity still has to match while the view reloads.
    scope.requireCurrent(complete: false);
    return Ingredient(
      id: id,
      name: normalized.name,
      carbsPer100g: normalized.carbsPer100g,
      fatPer100g: normalized.fatPer100g,
      fiberPer100g: normalized.fiberPer100g,
      proteinPer100g: normalized.proteinPer100g,
      nutritionConfidence: normalized.nutritionConfidence,
      isReference: normalized.isReference,
      carbsLabelMode: normalized.carbsLabelMode,
      brand: normalized.brand,
      barcode: normalized.barcode,
      iconAssetPath: normalized.iconAssetPath,
    );
  }

  @override
  Future<List<IngredientSearchItem>> searchIngredients(
    String query, {
    int limit = 20,
  }) async {
    if (!scope.isCurrent) return [];
    final read = readPublishedIngredientCatalog;
    final rows = read == null
        ? scope.family.rows.values.toList()
        : await read();
    if (!scope.isCurrent) return [];
    return FamilyIngredientSearchRepository(rows).search(query, limit: limit);
  }

  List<Meal> _meals() =>
      scope.family
          .ofKind('meals')
          .map((row) => decodeFamilyMirrorMeal(row['payload'] as Map))
          .toList()
        ..sort((a, b) => _historyTime(b).compareTo(_historyTime(a)));

  @override
  Stream<List<Meal>> watchMeals() => Stream.multi((controller) {
    if (!scope.isCurrent) {
      controller.add([]);
      controller.close();
      return;
    }
    void emit() {
      if (scope.isCurrent) {
        controller.add(_meals());
      } else {
        controller.add([]);
        controller.close();
      }
    }

    scope.family.addListener(emit);
    final disposal = scope.family.whenDisposed.listen(
      (_) => controller.close(),
    );
    controller.onCancel = () {
      scope.family.removeListener(emit);
      unawaited(disposal.cancel());
    };
    emit();
  });

  @override
  Stream<List<Meal>> watchMealsForToday() =>
      watchPlannedMealsForDay(DateTime.now());

  @override
  Stream<List<Meal>> watchPlannedMealsForDay(DateTime day) =>
      ((scope.isCurrent ? watchPublishedDashboardMeals?.call(day) : null) ??
              watchMeals())
          .map(
            (meals) =>
                meals.where((meal) {
                  if (meal.purpose != MealPurpose.meal ||
                      !mealStatusAppearsOnDashboard(meal.status)) {
                    return false;
                  }
                  if (meal.status != 'planned') return true;
                  final planned = meal.scheduleDate;
                  return planned != null &&
                      _dayKey(planned).compareTo(_dayKey(day)) >= 0;
                }).toList()..sort(
                  (a, b) => (a.plannedAt?.millisecondsSinceEpoch ?? 0)
                      .compareTo(b.plannedAt?.millisecondsSinceEpoch ?? 0),
                ),
          );

  @override
  Stream<List<Meal>> watchMealHistory() => watchMeals();

  @override
  Future<Meal?> findMeal(int id) async {
    if (!scope.isCurrent) return null;
    return _meals().where((meal) => meal.id == id).firstOrNull;
  }

  @override
  Future<Meal?> findMealForMonitoring(DateTime now) async =>
      throw UnsupportedError('Meal monitoring is a child operation');
}

String _dayKey(DateTime value) =>
    value.toLocal().toIso8601String().split('T').first;

DateTime _historyTime(Meal meal) =>
    meal.scheduleDate ??
    meal.createdAt ??
    DateTime.fromMillisecondsSinceEpoch(0);
