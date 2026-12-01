import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../common/l10n/language.dart';
import '../../../../core/domain/model/quick_low_treatment_item.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../ingredients/data/drafts/ingredient_draft.dart';
import '../../../ingredients/data/drafts/ingredient_draft_validation.dart';
import '../../../ingredients/data/persistence/insert_ingredient_draft.dart';
import '../../../ingredients/data/providers/ingredient_provider.dart'
    show insertIngredientPortionProvider;
import '../../../meals/data/domain/use_cases/resolve_meal_ingredient_grams_use_case.dart';
import '../../../meals/data/drafts/meal_draft.dart';
import '../../../portions/data/drafts/portion_draft.dart';
import '../../../portions/data/providers/portion_provider.dart';
import '../../data/mappers/quick_low_treatment_item_draft_mapper.dart';

part 'upsert_quick_low_treatment_item_use_case.g.dart';

@riverpod
UpsertQuickLowTreatmentItemUseCase upsertQuickLowTreatmentItemUseCase(Ref ref) {
  return UpsertQuickLowTreatmentItemUseCase(ref: ref);
}

class UpsertQuickLowTreatmentItemUseCase {
  const UpsertQuickLowTreatmentItemUseCase({required this.ref});

  final Ref ref;

  Future<QuickLowTreatmentItem> call({
    required int slot,
    required MealIngredientsDraft mealIngredient,
    QuickLowTreatmentItem? existingItem,
  }) async {
    final resolvedIngredient = await _resolveStoredPortionWeight(
      mealIngredient,
    );
    _validateQuickLowTreatmentItem(
      slot: slot,
      mealIngredient: resolvedIngredient,
    );

    final db = ref.read(databaseProvider);

    return db.transaction(() async {
      final ingredient = await insertIngredientDraft(
        db,
        resolvedIngredient.ingredient,
      );
      final portion = await ref.read(
        insertPortionProvider(
          resolvedIngredient.ingredientPortion.portion,
        ).future,
      );
      await ref.read(
        insertIngredientPortionProvider(
          ingredient,
          portion,
          resolvedIngredient.ingredientPortion.amount,
        ).future,
      );

      final item = resolvedIngredient.toQuickLowTreatmentItemCompanion(
        ingredient: ingredient,
        portion: portion,
        sortOrder: slot,
      );

      if (existingItem == null) {
        return db.quickLowTreatmentItemDao.insertQuickLowTreatmentItem(item);
      }

      return db.quickLowTreatmentItemDao.updateQuickLowTreatmentItem(
        existingItem.id,
        item,
      );
    });
  }

  Future<MealIngredientsDraft> _resolveStoredPortionWeight(
    MealIngredientsDraft mealIngredient,
  ) async {
    final portion = mealIngredient.ingredientPortion;
    final hasStoredPortion = portion.portion.maybeMap(
      existing: (_) => true,
      orElse: () => false,
    );
    if (portion.amount != 0 ||
        !hasStoredPortion ||
        mealIngredient.ingredient.getIngredientIdOrNull() == null) {
      return mealIngredient;
    }

    final grams = await ResolveMealIngredientGramsUseCase(
      ref,
    ).resolveGramsPerPortion(mealIngredient);
    return mealIngredient.copyWith(
      ingredientPortion: portion.copyWith(amount: grams),
    );
  }

  void _validateQuickLowTreatmentItem({
    required int slot,
    required MealIngredientsDraft mealIngredient,
  }) {
    if (slot < 1 || slot > maxQuickLowTreatmentItems) {
      throw RangeError.range(slot, 1, maxQuickLowTreatmentItems, 'slot');
    }
    if (!mealIngredient.ingredient.hasEnergyMacros) {
      throw ArgumentError(lang.ingredientEnergyMacrosRequired);
    }
    if (mealIngredient.amount <= 0) {
      throw ArgumentError(lang.uiTheQuickLowTreatmentAmountMustBeGreaterThan);
    }
    final hasPortion = mealIngredient.ingredientPortion.portion.maybeMap(
      empty: (_) => false,
      orElse: () => true,
    );
    if (hasPortion && mealIngredient.ingredientPortion.amount <= 0) {
      throw ArgumentError(lang.uiPortionWeightMustBeGreaterThan0G);
    }
  }
}
