import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/presentation/collections/views/meal_history_view.dart';
import '../../../../common/widgets/add_meal_icon.dart';
import '../../../../common/widgets/delete_confirmation_dialog.dart';
import '../../../../common/widgets/search_bar_action_button.dart';
import '../../../../core/domain/model/meal.dart' as domain;
import '../../../ingredients/data/providers/ingredient_filter_controller.dart';
import '../../data/providers/meal_draft_provider.dart';
import '../controllers/meal_list_controller.dart';

class MealList extends ConsumerWidget {
  const MealList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final listState = ref.watch(mealListControllerProvider);
    final canDelete = ref.watch(permissionsProvider).canDeleteMeal;
    final controller = ref.read(mealListControllerProvider.notifier);
    ref.listen(ingredientFilterProvider, (_, _) {
      controller.setIngredientFilterItems(ref.read(ingredientFilterProvider));
    });

    Future<void> openMealDetails(domain.Meal meal) async {
      await context.router.push<int>(routes.MealRoute(mealId: meal.id));
    }

    return MealHistoryView(
      filter: listState.filter,
      onQueryChanged: controller.setQuery,
      allowIngredientSelection: true,
      recordAction: SearchBarActionButton(
        icon: const AddMealIcon(),
        label: context.lang.mealSummaryExtraAdd,
        tooltip: context.lang.uiRecordAPastMeal,
        onPressed: () {
          ref.read(mealDraftProvider.notifier).reset();
          context.router.push(routes.AddMealRoute(retrospective: true));
        },
      ),
      open: openMealDetails,
      delete: canDelete
          ? (meal) => _confirmAndDeleteMeal(
              context: context,
              controller: controller,
              meal: meal,
            )
          : null,
    );
  }

  Future<bool> _confirmAndDeleteMeal({
    required BuildContext context,
    required MealListController controller,
    required domain.Meal meal,
  }) async {
    final confirmed = await showDeleteConfirmationDialog(
      context,
      title: context.lang.mealDeleteTitle,
      message: context.lang.mealDeleteMessage(meal.name),
      confirmLabel: context.lang.mealDeleteConfirm,
    );
    if (!confirmed || !context.mounted) {
      return false;
    }

    final messenger = ScaffoldMessenger.of(context);
    try {
      await controller.deleteMeal(meal.id);
      if (!context.mounted) {
        return true;
      }
      messenger.showSnackBar(
        SnackBar(content: Text(context.lang.mealDeleteSuccess)),
      );
      return true;
    } catch (error) {
      if (context.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(context.lang.mealDeleteFailed(error))),
        );
      }
      return false;
    }
  }
}
