import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../features/meals/data/domain/use_cases/load_meal_page_by_filter_use_case.dart';
import '../../../../features/meals/data/models/meal_list_filter.dart';
import '../../../../features/meals/presentation/controllers/meal_list_controller.dart';
import '../models/collection_state.dart';
import 'meals_controller.dart';

typedef MealHistoryRequest = ({MealListFilter filter, String? category});

typedef MealHistoryReader =
    MealsController Function(Ref ref, MealHistoryRequest request);

/// The root uses Drift. A family scope supplies its read implementation here.
final mealHistoryReaderProvider = Provider<MealHistoryReader>(
  (ref) => _readDriftMealHistory,
  dependencies: const [],
);

final mealHistoryProvider = Provider.autoDispose
    .family<MealsController, MealHistoryRequest>(
      (ref, request) => ref.watch(mealHistoryReaderProvider)(ref, request),
      dependencies: [mealHistoryReaderProvider],
    );

MealsController _readDriftMealHistory(Ref ref, MealHistoryRequest request) {
  final limit = ref.watch(
    mealListControllerProvider.select((state) => state.visibleLimit),
  );
  final controller = ref.read(mealListControllerProvider.notifier);
  final window = mealListWindowProvider(
    filter: request.filter,
    category: request.category,
    limit: limit,
  );
  final meals = ref.watch(window);
  final items = meals.value ?? const [];
  return MealsController(
    state: CollectionState(
      items: items,
      loading: meals.isLoading && items.isEmpty,
      loadingMore: meals.isLoading && items.isNotEmpty,
      hasMore: items.length == limit,
      failed: meals.hasError,
    ),
    onLoadMore: controller.loadNextPage,
    onRetry: () => ref.invalidate(window),
    open: null,
  );
}
