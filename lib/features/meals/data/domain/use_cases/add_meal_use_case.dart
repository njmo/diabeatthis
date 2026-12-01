import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../../common/l10n/language.dart';
import '../../../../../core/domain/model/ingredient.dart' as domain;
import '../../../../../core/domain/model/meal.dart';
import '../../../../../core/domain/model/meal_plan_day.dart';
import '../../../../../core/drift/database_impl.dart'
    show MealIngredientsCompanion;
import '../../../../../core/drift/providers/database_provider.dart';
import '../../../../../core/logger/logger.dart';
import '../../../../ingredients/data/drafts/ingredient_draft.dart';
import '../../../../ingredients/data/drafts/ingredient_draft_validation.dart';
import '../../../../ingredients/data/icons/ingredient_icon_provider.dart';
import '../../../../ingredients/data/persistence/insert_ingredient_draft.dart';
import '../../../../portions/data/persistence/resolve_portion_selection.dart';
import '../../drafts/meal_draft.dart';
import '../../persistence/insert_meal_draft.dart';
import '../../providers/meal_ingredients_list_provider.dart';

part 'add_meal_use_case.g.dart';

@Riverpod(keepAlive: true)
AddMealUseCase addMealUseCase(Ref ref) {
  return AddMealUseCase(ref: ref);
}

class AddMealUseCase with Logging {
  final Ref ref;

  const AddMealUseCase({required this.ref});

  Future<Meal> call(
    MealDraft draft, {
    bool suggestMissingIcons = true,
    bool logContent = true,
  }) async {
    await _validateMealDraft(draft);

    final db = ref.read(databaseProvider);
    final writer = ref.read(mealWritePortProvider);

    final icons = ref.read(ingredientIconServiceProvider);
    final savedIngredients = <IngredientDraft, domain.Ingredient>{};
    final result = await writer.transaction(() async {
      if (logContent) logI('Adding ${draft.name}');
      final meal = await insertMealDraft(writer, draft);
      if (logContent) logI('Added ${meal.name}');

      for (final mealIngredient in draft.mealIngredients) {
        final ingredientDraft = mealIngredient.ingredient;
        final ingredient =
            savedIngredients[ingredientDraft] ??
            await insertIngredientDraft(
              db,
              ingredientDraft.copyWith(
                iconAssetPath:
                    ingredientDraft.iconAssetPath ??
                    icons.cached(ingredientDraft.name, ingredientDraft.brand),
              ),
            );
        savedIngredients[ingredientDraft] = ingredient;
        if (logContent) logI('Added ${ingredient.name}');

        final portion = await resolvePortionSelection(
          db,
          mealIngredient.ingredientPortion.portion,
        );
        if (logContent) logI('Added ${portion?.name ?? 'no portion'}');

        if (portion != null) {
          final currentConversion = await db.portionDao.getGramsPerPortion(
            ingredient.id,
            portion.id,
          );
          if (currentConversion != null &&
              (currentConversion - mealIngredient.ingredientPortion.amount)
                      .abs() >
                  0.000001) {
            throw StateError(
              'The portion conversion changed after this meal was reviewed',
            );
          }
          await db.insertIngredientPortion(
            ingredient.id,
            portion.id,
            mealIngredient.ingredientPortion.amount,
          );
        }

        await db.mealIngredientsDao.add(
          MealIngredientsCompanion.insert(
            mealId: meal.id,
            ingredientId: ingredient.id,
            portionId: Value(portion?.id),
            amount: Value(mealIngredient.amount),
            quantityConfidence: mealIngredient.quantityConfidence,
            nutritionConfidenceOverride: Value(
              mealIngredient.nutritionConfidenceOverride,
            ),
          ),
        );
        logI('Added meal ingredient');
      }

      return meal;
    });
    for (final ingredient in savedIngredients.values) {
      if (suggestMissingIcons &&
          ingredient.iconAssetPath == null &&
          ref.mounted) {
        try {
          final currentIcons = ref.read(ingredientIconServiceProvider);
          unawaited(
            persistIngredientIcon(
              db,
              currentIcons,
              ingredient.id,
              ingredient.name,
              ingredient.brand,
            ),
          );
        } catch (_) {
          // Optional classification cannot fail a completed meal save.
        }
      }
    }
    return result;
  }

  Future<void> _validateMealDraft(MealDraft draft) async {
    if (draft.plannedDay != null &&
        !isUpcomingMealPlanDay(draft.plannedDay, clock.now())) {
      throw ArgumentError(lang.planningInvalidDraft);
    }
    if (draft.mealIngredients.isEmpty) {
      throw ArgumentError(lang.uiAMealMustContainAtLeastOneIngredient);
    }

    for (final mealIngredient in draft.mealIngredients) {
      mealIngredient.ingredient.validateMacroRanges();
      final confidence = mealIngredient.nutritionConfidenceOverride;
      if (confidence != null &&
          (!confidence.isFinite || confidence < 0 || confidence > 1)) {
        throw ArgumentError(
          'Meal nutrition confidence must be between zero and one',
        );
      }
      if (!mealIngredient.ingredient.hasEnergyMacros) {
        throw ArgumentError(lang.ingredientEnergyMacrosRequired);
      }
    }

    if (!await _hasActionableCarbs(draft)) {
      throw ArgumentError(lang.mealActionableCarbsRequired);
    }
  }

  Future<bool> _hasActionableCarbs(MealDraft draft) async {
    final macros = await calculateMealIngredientsMacronutrients(
      ref,
      draft.mealIngredients,
    );
    if (macros.netCarbsTotal > 0) {
      return true;
    }

    return macros.extendedCarbsTotal > 0;
  }
}
