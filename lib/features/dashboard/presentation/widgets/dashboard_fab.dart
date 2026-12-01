import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/meal/meal_category.dart';
import '../../../../common/theme/app_design_tokens.dart';
import '../../../../common/widgets/anchored_fab_menu.dart';
import '../../../../common/widgets/fab_action_option.dart';
import '../../../../common/widgets/responsive_bottom_sheet.dart';
import '../../../../core/domain/model/meal.dart';
import '../../../../core/logger/logger.dart';
import '../../../activity/data/providers/activity_provider.dart';
import '../../../activity/data/services/save_activity_action.dart';
import '../../../low_treatment/presentation/widgets/low_treatment_sheet.dart';
import '../../../manual_events/presentation/widgets/manual_event_sheet.dart';
import '../../../meal_photo/presentation/widgets/meal_photo_action.dart';
import '../../../meals/data/domain/use_cases/add_meal_use_case.dart';
import '../../../meals/data/drafts/meal_draft.dart';
import '../../../meals/data/providers/meal_activation_guard_provider.dart';
import '../../../meals/data/providers/meal_draft_provider.dart';
import '../../../meals/presentation/widgets/add_meal_ingredient.dart';
import '../utils/meal_status_dialog_result_handler.dart';
import '../utils/show_meal_status_dialog.dart';
import 'dashboard_activity_sheet.dart';

class DashboardFAB extends HookConsumerWidget with Logging {
  const DashboardFAB({
    super.key,
    this.submitMealPhoto,
    this.submitMeal,
    this.submitActivity,
    this.requestLowTreatment,
  });

  final VoidCallback? submitMealPhoto;
  final VoidCallback? submitMeal;
  final VoidCallback? submitActivity;
  final VoidCallback? requestLowTreatment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = useState(false);
    final permissions = ref.watch(permissionsProvider);
    final mealBlockingActivation = permissions.canStartQuickMeal && open.value
        ? ref.watch(anyMealBlockingActivationProvider)
        : null;

    VoidCallback closeThen(VoidCallback action) => () {
      open.value = false;
      action();
    };

    final quickActions = [
      if (permissions.canRecordLowTreatment)
        FabActionOption(
          tile: true,
          accent: AppColors.hypo,
          icon: Icons.local_drink_outlined,
          label: context.lang.dashboardRecordLowTreatment,
          onTap: closeThen(() => showLowTreatmentSheet(context)),
        ),
      if (permissions.canRequestLowTreatment && requestLowTreatment != null)
        FabActionOption(
          tile: true,
          accent: AppColors.hypo,
          icon: Icons.local_drink_outlined,
          label: context.lang.dashboardRequestLowTreatment,
          onTap: closeThen(requestLowTreatment!),
        ),
      if (permissions.canStartQuickMeal)
        FabActionOption(
          tile: true,
          accent: AppColors.quickSnack,
          icon: Icons.bakery_dining_rounded,
          label: context.lang.dashboardQuickMeal,
          enabled: mealBlockingActivation?.asData?.value == null,
          onTap: closeThen(() => _startQuickMeal(context, ref)),
        ),
      if (permissions.canStartActivity)
        FabActionOption(
          tile: true,
          accent: AppColors.activity,
          icon: Icons.directions_run,
          label: context.lang.dashboardStartActivity,
          onTap: closeThen(() => _startActivity(context, ref)),
        ),
      if (permissions.canPlanActivity && submitActivity != null)
        FabActionOption(
          tile: true,
          accent: AppColors.activity,
          icon: Icons.directions_run,
          label: context.lang.familyPlanActivity,
          onTap: closeThen(submitActivity!),
        ),
      if (permissions.canRecordStress)
        FabActionOption(
          tile: true,
          accent: AppColors.stress,
          icon: Icons.event_note_outlined,
          label: context.lang.dashboardRegisterStress,
          onTap: closeThen(() => showManualEventSheet(context)),
        ),
    ];

    return AnchoredFabMenu(
      menuWidth: 360,
      open: open.value,
      onToggle: () => open.value = !open.value,
      onDismiss: () => open.value = false,
      actions: [
        if (open.value && permissions.canCreateMeal) ...[
          if (submitMealPhoto case final action?)
            FabActionOption(
              tile: true,
              horizontal: true,
              icon: Icons.add_a_photo_outlined,
              label: context.lang.mealPhotoTitle,
              onTap: closeThen(action),
            )
          else if (submitMeal == null)
            MealPhotoAction(
              tile: true,
              horizontal: true,
              onOpening: () => open.value = false,
            ),
          ...[
            const SizedBox(height: 8),
            FabActionOption(
              tile: true,
              horizontal: true,
              accent: AppColors.meal,
              icon: Icons.restaurant,
              label: context.lang.dashboardPlanMeal,
              onTap: closeThen(
                submitMeal ??
                    () {
                      ref.read(mealDraftProvider.notifier).reset();
                      context.router.push(routes.AddMealRoute());
                    },
              ),
            ),
          ],
        ],
        if (open.value && quickActions.isNotEmpty) ...[
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 8.0;
              final minimumTileWidth = MediaQuery.textScalerOf(context)
                  .scale(130);
              final columns = constraints.maxWidth >= 2 * minimumTileWidth + gap
                  ? 2
                  : 1;
              return Column(
                spacing: gap,
                children: [
                  for (var start = 0; start < quickActions.length; start += columns)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: gap,
                        children: [
                          for (var offset = 0; offset < columns; offset++)
                            Expanded(
                              child: start + offset < quickActions.length
                                  ? quickActions[start + offset]
                                  : const SizedBox.shrink(),
                            ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }

  Future<void> _startQuickMeal(BuildContext context, WidgetRef ref) async {
    final blockingMeal = await ref.refresh(
      currentMealBlockingActivationProvider.future,
    );
    if (blockingMeal != null) {
      return;
    }
    if (!context.mounted) {
      return;
    }
    ref.read(mealDraftProvider.notifier).reset();
    final mealIngredient =
        await showResponsiveBottomSheet<MealIngredientsDraft>(
          context: context,
          useRootNavigator: false,
          isScrollControlled: true,
          builder: (_) => AddMealIngredient(),
        );
    if (mealIngredient != null) {
      final draft = ref.read(mealDraftProvider.notifier);
      draft.addMealIngredient(mealIngredient);
      draft.planWithoutHour(DateTime.now());
      draft.setCategory(MealCategory.snack);
      draft.setName("QM: ${mealIngredient.ingredient.name}");
      final quickMealDraft = ref.read(mealDraftProvider);
      late final Meal addedMeal;
      try {
        addedMeal = await ref.read(addMealUseCaseProvider).call(quickMealDraft);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_addMealErrorMessage(context, e))),
          );
        }
        ref.read(mealDraftProvider.notifier).reset();
        return;
      }

      if (!context.mounted) {
        return;
      }

      final result = await showMealStatusDialog(
        context: context,
        meal: addedMeal,
      );
      if (result != null && context.mounted) {
        await handleMealStatusDialogResult(
          context: context,
          ref: ref,
          meal: addedMeal,
          result: result,
          openSummaryAfterEaten: false,
        );
      }
      ref.read(mealDraftProvider.notifier).reset();
    }
  }

  Future<void> _startActivity(BuildContext context, WidgetRef ref) async {
    final action = await showResponsiveBottomSheet<DashboardActivityAction>(
      context: context,
      useRootNavigator: false,
      isScrollControlled: true,
      builder: (_) => const DashboardActivitySheet(),
    );
    if (action == null || !context.mounted) return;
    await _saveActivityLog(context, ref, action);
  }

  Future<void> _saveActivityLog(
    BuildContext context,
    WidgetRef ref,
    DashboardActivityAction action,
  ) async {
    try {
      logI('Adding activity log');
      await saveActivityAction(ref, action);
      ref.invalidate(getPendingActivityProvider);
    } catch (e) {
      if (context.mounted) {
        await showActivityAddFailedDialog(context);
      }
    }
  }

  Future<void> showActivityInProgressDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(context.lang.dashboardActivityInProgressTitle),
          content: Text(context.lang.dashboardActivityInProgressMessage),
        );
      },
    );
  }

  Future<void> showActivityAddFailedDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(context.lang.dashboardActivityAddFailedTitle),
          content: Text(context.lang.dashboardActivityAddFailedMessage),
        );
      },
    );
  }
}

String _addMealErrorMessage(BuildContext context, Object error) {
  if (error is ArgumentError && error.message is String) {
    return error.message as String;
  }

  return context.lang.dashboardAddMealFailed;
}
