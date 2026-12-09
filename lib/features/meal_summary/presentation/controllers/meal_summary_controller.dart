import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../meals/data/drafts/meal_draft.dart';
import '../../domain/use_cases/finalize_meal_summary_use_case.dart';
import '../../domain/use_cases/load_meal_summary_data_use_case.dart';
import '../models/meal_summary_draft.dart';
import '../models/meal_summary_item_draft.dart';
import '../utils/meal_add_on_draft.dart';
import '../utils/meal_summary_formatters.dart';

part 'meal_summary_controller.g.dart';

@riverpod
class MealSummaryControllerNotifier extends _$MealSummaryControllerNotifier {
  @override
  Future<MealSummaryDraft> build(int mealId) async {
    final useCase = ref.read(loadMealSummaryDataUseCaseProvider);
    final data = await useCase.call(mealId);

    final itemIds = <int>[];
    final itemsById = <int, MealSummaryItemDraft>{};

    for (final item in data.items) {
      itemIds.add(item.id);
      itemsById[item.id] = MealSummaryItemDraft(
        name: item.name,
        mealIngredientId: item.id,
        plannedAmount: item.plannedAmount,
        reportedAmount: item.reportedAmount,
        amountLabel: mealSummaryAmountLabel(item),
        netCarbsPerAmount: item.netCarbsPerAmount,
        consumedAmount: item.consumedAmount,
        consumedConfidence: item.consumedConfidence,
        gramsPerAmount: item.gramsPerAmount,
        isExtra: item.isExtra,
        carbsPerAmount: item.carbsPerAmount,
        fatPerAmount: item.fatPerAmount,
        proteinPerAmount: item.proteinPerAmount,
        fiberPerAmount: item.fiberPerAmount,
      );
    }

    return MealSummaryDraft(
      mealId: mealId,
      mealStatus: data.mealStatus,
      itemIds: itemIds,
      itemsById: itemsById,
      extraItems: [],
    );
  }

  void prepareAddOn({double? totalMultiplier}) {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(
      prepareMealAddOnDraft(current, totalMultiplier: totalMultiplier),
    );
  }

  void setConsumedAmount(int mealIngredientId, double value) {
    final current = state.value;
    if (current == null) return;

    final item = current.itemsById[mealIngredientId];
    if (item == null) return;

    state = AsyncData(
      current.copyWith(
        itemsById: {
          ...current.itemsById,
          mealIngredientId: item.copyWith(
            consumedAmount: value < 0 ? 0 : value,
          ),
        },
      ),
    );
  }

  void setReportedPortionFactor(double factor, {bool clearExtras = false}) {
    final current = state.value;
    if (current == null || !factor.isFinite || factor < 0) return;
    state = AsyncData(
      current.copyWith(
        extraItems: clearExtras ? [] : current.extraItems,
        itemsById: {
          for (final entry in current.itemsById.entries)
            entry.key: entry.value.copyWith(
              consumedAmount: entry.value.reportedAmount * factor,
            ),
        },
      ),
    );
  }

  /// Returns whether the meal now waits for a saved calculator request.
  Future<bool> saveSummary({
    MealSummarySaveMode mode = MealSummarySaveMode.finishMeal,
  }) async {
    final current = state.value;
    if (current == null) return false;

    state = const AsyncLoading();

    try {
      final useCase = ref.read(finalizeMealSummaryUseCaseProvider);
      final requestSaved = await useCase.call(current, mode: mode);
      state = AsyncData(current);
      return requestSaved;
    } catch (e, st) {
      state = AsyncError(e, st);
      rethrow;
    }
  }

  void setConsumedConfidence(int mealIngredientId, double value) {
    final current = state.value;
    if (current == null) return;

    final item = current.itemsById[mealIngredientId];
    if (item == null) return;

    state = AsyncData(
      current.copyWith(
        itemsById: {
          ...current.itemsById,
          mealIngredientId: item.copyWith(consumedConfidence: value),
        },
      ),
    );
  }

  void addExtraItem(MealIngredientsDraft item) {
    final current = state.value;
    if (current == null) return;

    state = AsyncData(
      current.copyWith(extraItems: [...current.extraItems, item]),
    );
  }

  void removeExtraItem(MealIngredientsDraft item) {
    final current = state.value;
    if (current == null) return;

    state = AsyncData(
      current.copyWith(
        extraItems: current.extraItems.where((e) => e != item).toList(),
      ),
    );
  }

  void replaceExtraItem(
    MealIngredientsDraft oldItem,
    MealIngredientsDraft newItem,
  ) {
    final current = state.value;
    if (current == null) return;

    state = AsyncData(
      current.copyWith(
        extraItems: [
          for (final item in current.extraItems)
            if (item == oldItem) newItem else item,
        ],
      ),
    );
  }
}
