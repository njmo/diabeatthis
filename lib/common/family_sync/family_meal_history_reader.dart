import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/decode_family_mirror_meal.dart';
import '../../core/domain/model/meal.dart';
import '../../core/domain/model/meal_status_flow.dart';
import '../meal/meal_category.dart';
import '../presentation/collections/controllers/meal_history_provider.dart';
import '../presentation/collections/controllers/meals_controller.dart';
import '../presentation/collections/models/collection_state.dart';
import 'family_planning_controller.dart';

MealHistoryReader familyMealHistoryReader(FamilyPlanningController session) {
  return (Ref ref, MealHistoryRequest request) {
    final changed = ref.invalidateSelf;
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    final rows = session.rows.values.toList();
    return MealsController(
      state: CollectionState(
        items: familyMealHistory(
          rows,
          preserveOrder: session.pagedMealHistory,
          query: session.pagedMealHistory ? '' : request.filter.query,
          category: session.pagedMealHistory
              ? null
              : MealCategory.fromStorage(request.category),
        ),
        loading:
            !session.failed &&
            rows.isEmpty &&
            (session.busy ||
                session.pagedMealHistory &&
                    !session.historyReady &&
                    !session.historyHasMore),
        loadingMore: session.historyLoadingMore,
        hasMore: session.historyHasMore,
        failed: session.failed || session.historyMoreFailed,
      ),
      onRetry: session.historyMoreFailed
          ? session.loadMoreMealHistory
          : session.refresh,
      onLoadMore: session.loadMoreMealHistory,
      open: null,
    );
  };
}

List<Meal> familyPlanningMeals(
  Iterable<Map<String, dynamic>> rows, {
  DateTime? dashboardDay,
  required bool newestFirst,
}) {
  final meals = familyMealHistory(rows, preserveOrder: true);
  if (dashboardDay != null) {
    final day = dashboardDay.toLocal();
    final dayKey = day.toIso8601String().split('T').first;
    meals.retainWhere((meal) {
      if (!mealStatusAppearsOnDashboard(meal.status)) return false;
      if (meal.status != 'planned') return true;
      final planned = meal.plannedAt;
      if (planned == null) return meal.plannedDay == dayKey;
      return planned.year == day.year &&
          planned.month == day.month &&
          planned.day == day.day;
    });
  }
  return meals..sort((a, b) {
    final timeA = a.plannedAt?.millisecondsSinceEpoch ?? 0;
    final timeB = b.plannedAt?.millisecondsSinceEpoch ?? 0;
    return newestFirst ? timeB.compareTo(timeA) : timeA.compareTo(timeB);
  });
}

List<Meal> familyMealHistory(
  Iterable<Map<String, dynamic>> rows, {
  bool preserveOrder = false,
  String query = '',
  MealCategory? category,
}) {
  final search = query.trim().toLowerCase();
  final meals = rows
      .where((row) => row['kind'] == 'meals' && row['deleted'] != true)
      .map((row) => decodeFamilyMirrorMeal(row['payload'] as Map))
      .where(
        (meal) =>
            meal.name.toLowerCase().contains(search) &&
            (category == null || meal.category == category),
      )
      .toList();
  if (!preserveOrder) {
    meals.sort((a, b) => _sortTime(b).compareTo(_sortTime(a)));
  }
  return meals;
}

DateTime _sortTime(Meal meal) =>
    meal.scheduleDate ??
    meal.createdAt ??
    DateTime.fromMillisecondsSinceEpoch(0);
