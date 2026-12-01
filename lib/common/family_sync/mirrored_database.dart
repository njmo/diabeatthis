import 'dart:async';

import '../../core/domain/database.dart';
import '../../core/domain/model/ingredient.dart';
import '../../core/domain/model/meal.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../ingredient_catalog/ingredient_search_item.dart';
import '../meal/meal_write_port.dart';

/// Signals the sole publisher to load committed changes from the durable store.
abstract interface class MirrorPublication {
  void requestSync();
  void cancelPendingRun();
}

final class _MirrorTransaction {
  bool changed = false;
}

/// Reads and commits through the local database. Capture is installed in the
/// local adapter, so cascades and independent writers share the same queue.
final class MirroredDatabase
    implements
        Database,
        FamilyMealCreator,
        IngredientCreationAvailability,
        MealWriter,
        MealWritePort {
  MirroredDatabase({
    required this.local,
    required this.localMeals,
    required this.remote,
  });

  final Database local;
  final MealWritePort localMeals;
  final MirrorPublication? remote;

  @override
  Future<void> cancelMirroringQueue() async {
    remote?.cancelPendingRun();
    await local.cancelMirroringQueue();
  }

  @override
  bool get canCreateIngredient {
    final database = local;
    return database is! IngredientCreationAvailability ||
        (database as IngredientCreationAvailability).canCreateIngredient;
  }

  final Object _transactionKey = Object();

  @override
  Future<List<IngredientSearchItem>> searchIngredients(
    String query, {
    int limit = 20,
  }) => local.searchIngredients(query, limit: limit);

  @override
  Future<int> createFamilyMeal(Map<String, Object?> values) {
    final database = local;
    if (database is! FamilyMealCreator) {
      throw UnsupportedError('Family meal creation is unavailable here');
    }
    return _mutate(
      () => (database as FamilyMealCreator).createFamilyMeal(values),
      (_) => true,
    );
  }

  @override
  Future<Ingredient> createIngredient(IngredientDraft draft) => _mutate(
    () => local.createIngredient(draft),
    (_) => draft.getIngredientIdOrNull() == null,
  );

  @override
  Stream<List<Meal>> watchMeals() => local.watchMeals();

  @override
  Stream<List<Meal>> watchMealsForToday() => local.watchMealsForToday();

  @override
  Stream<List<Meal>> watchPlannedMealsForDay(DateTime day) =>
      local.watchPlannedMealsForDay(day);

  @override
  Stream<List<Meal>> watchMealHistory() => local.watchMealHistory();

  @override
  Future<Meal?> findMeal(int id) => local.findMeal(id);

  @override
  Future<Meal?> findMealForMonitoring(DateTime now) =>
      local.findMealForMonitoring(now);

  @override
  Future<T> transaction<T>(Future<T> Function() action) async {
    final parent = Zone.current[_transactionKey] as _MirrorTransaction?;
    final current = _MirrorTransaction();
    final result = await localMeals.transaction(
      () => runZoned(action, zoneValues: {_transactionKey: current}),
    );
    if (current.changed) {
      if (parent == null) {
        // A wake failure cannot undo a local commit. Startup and resume scan
        // the durable queue again.
        final publication = remote;
        if (publication != null) {
          Future<void>.sync(publication.requestSync).ignore();
        }
      } else {
        parent.changed = true;
      }
    }
    return result;
  }

  Future<T> _mutate<T>(
    Future<T> Function() action,
    bool Function(T result) changed,
  ) async {
    if (remote == null) return action();
    final current = Zone.current[_transactionKey] as _MirrorTransaction?;
    if (current == null) {
      return transaction(() => _mutate(action, changed));
    }
    final result = await action();
    if (changed(result)) current.changed = true;
    return result;
  }

  @override
  Future<Meal> create(MealCreation draft) =>
      _mutate(() => localMeals.create(draft), (_) => true);

  @override
  Future<int> update(int id, MealUpdate changes) =>
      _mutate(() => localMeals.update(id, changes), (count) => count != 0);

  @override
  Future<void> delete(int id) async {
    await _mutate(() => localMeals.delete(id), (_) => true);
  }

  @override
  Future<void> deleteMeal(int id) => delete(id);

  @override
  Future<bool> tryUpdateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  }) => _mutate(
    () => localMeals.tryUpdateMealStatus(id, status, occurredAt: occurredAt),
    (changed) => changed,
  );

  @override
  Future<void> setMealStatus(int id, String status) async {
    await tryUpdateMealStatus(id, status);
  }

  @override
  Future<bool> interruptMeal(int id, {String? expectedStatus}) => _mutate(
    () => localMeals.interruptMeal(id, expectedStatus: expectedStatus),
    (changed) => changed,
  );

  @override
  Future<bool> summarizeConfirmedMealAfterBolus(int mealId) => _mutate(
    () => localMeals.summarizeConfirmedMealAfterBolus(mealId),
    (changed) => changed,
  );
}
