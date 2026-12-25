import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../app/providers/app_event_router_provider.dart';
import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/meal/calculator/meal_calculator_entries_provider.dart';
import '../../../../common/meal/meal_bolus_shortfall.dart';
import '../../../../common/meal/meal_display_name.dart';
import '../../../../common/meal/meal_next_step.dart';
import '../../../../common/meal/meal_progress_plan.dart';
import '../../../../common/meal/meal_treatment_surplus.dart';
import '../../../../common/meal/open_meal_add_on.dart';
import '../../../../common/meal/open_meal_completion.dart';
import '../../../../common/meal_advisor/presentation/remote/child_meal_decision_meal_action.dart';
import '../../../../common/monitoring/meal_wait_status.dart';
import '../../../../common/notifications/scoped_notification_cancellation.dart';
import '../../../../common/presentation/dashboard/dashboard_meal_sections.dart';
import '../../../../common/widgets/meal_progress/active_meal_progress_card.dart';
import '../../../../common/widgets/meal_progress/meal_next_step_panel.dart';
import '../../../../common/widgets/meal_progress/meal_progress_steps.dart';
import '../../../../common/widgets/meal_progress/show_meal_interruption_dialog.dart';
import '../../../../core/data/provider/parent_controller_provider.dart';
import '../../../../core/data_sources/config/data_source_config.dart';
import '../../../../core/domain/model/extended_carb.dart';
import '../../../../core/domain/model/meal.dart' as domain;
import '../../../../core/domain/model/meal_status_flow.dart';
import '../../../../core/drift/database_impl.dart' show DatabaseImpl;
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../core/notifications/domain/models/notification_event_type.dart';
import '../../../../core/notifications/domain/models/notification_key.dart';
import '../../../../core/notifications/providers/notifications_controller_provider.dart';
import '../../../../foreground/event/internal/meal_bolus_continued_manually.dart';
import '../../../dashboard/data/providers/time_now_provider.dart';
import '../../../dashboard/presentation/controllers/dashboard_controller.dart';
import '../../../dashboard/presentation/utils/meal_status_dialog_result_handler.dart';
import '../../../dashboard/presentation/utils/show_meal_status_dialog.dart';
import '../../data/domain/use_cases/continue_meal_without_bolus_link.dart';
import '../../data/domain/use_cases/link_calculator_entry_and_continue.dart';
import '../../data/domain/use_cases/link_meal_extended_carb.dart';
import '../../data/providers/meal_activation_guard_provider.dart';
import '../../data/providers/meal_add_on_bolus_context_provider.dart';
import '../../data/providers/meal_calculator_entry_candidates_provider.dart';
import '../../data/providers/meal_extended_carb_choices_provider.dart';
import '../utils/finish_meal_without_extended_carbs.dart';
import '../utils/start_eating_without_extended_carbs.dart';
import 'meal_details/meal_detail_formatters.dart';
import 'meal_progress/active_meal_add_on_bolus_action.dart';
import 'meal_progress/active_meal_steps.dart';
import 'meal_progress/active_meal_wait_footer.dart';
import 'meal_progress/delete_dashboard_meal.dart';
import 'meal_progress/meal_calculator_entry_picker.dart';
import 'meal_progress/meal_extended_carb_picker.dart';
import 'meal_progress/meal_schedule_labels.dart';
import 'meal_progress/meal_schedule_tile.dart';

class MealListToday extends ConsumerWidget {
  const MealListToday({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const role = ApplicationDeviceMode.patient;
    final controller = ref.watch(dashboardControllerProvider(role));
    final parentModeEnabled = ref.watch(parentModeProvider);
    final blocking = ref.watch(anyMealBlockingActivationProvider).asData?.value;
    final sections =
        ref
            .watch(
              dashboardMealsViewProvider((role: role, blockingMeal: blocking)),
            )
            .value ??
        controller.meals(const [], blockingMeal: blocking);
    final now = ref.watch(timeNowProvider).asData?.value ?? clock.now();
    final blockingMeal = sections.blockingMeal;
    final activeMeals = sections.active;
    final treatmentSurpluses = activeMeals.isEmpty
        ? null
        : ref.watch(mealTreatmentSurplusesProvider).value;
    final calculatorEntries =
        activeMeals.any((meal) => meal.status == 'waiting-for-bolus')
        ? ref.watch(mealCalculatorEntriesProvider).value
        : null;
    final firstRequests =
        activeMeals.any(
          (meal) =>
              meal.status == 'waiting-for-bolus' ||
              meal.status == 'bolused-waiting',
        )
        ? ref.watch(mealFirstRequestAmountsProvider).value
        : null;
    // The warning names no doses: the app does not recommend insulin.
    final bolusWarnings = {
      for (final meal in activeMeals)
        meal.id: [
          if (ref
                  .watch(mealBolusShortfallsProvider(meal.id))
                  .value
                  ?.isNotEmpty ??
              false)
            lang.mealBolusBelowCalculator,
        ],
    };
    final aapsBolusLabels = {
      for (final meal in activeMeals)
        meal.id: [
          for (final record
              in ref.watch(mealBolusRecordsProvider(meal.id)).value ??
                  const <MealBolusRecord>[])
            if (record.cancelled)
              lang.mealBolusCancelledInAaps
            // A recorded bolus shows as the done bolus step, without its
            // dose: the app does not recommend insulin.
            else if (record.source == TreatmentsSource.aaps &&
                record.recorded == null)
              lang.mealAapsCalculatorUsed,
        ].nonNulls.toList(),
    };
    final addOnRequests = {
      for (final meal in activeMeals)
        meal.id: ref.watch(mealAddOnBolusContextProvider(meal.id)),
    };
    final addOnProgress = {
      for (final meal in activeMeals)
        meal.id: addOnRequests[meal.id]!.asData?.value,
    };

    final progressPlans = {
      for (final meal in activeMeals)
        meal.id: watchActiveMealPlan(
          ref,
          meal,
          fallbackAddOn: addOnProgress[meal.id],
        ),
    };
    bool waitingForExtraBolus(domain.Meal meal) =>
        meal.status == 'eating-extra' &&
        progressPlans[meal.id]?.currentStage == MealProgressStage.bolus;
    final waitState =
        activeMeals.any((meal) => meal.status == 'bolused-waiting')
        ? ref.watch(mealWaitStatusProvider).value
        : null;
    final waitNow = waitState?.waitingForExtendedCarbs == true
        ? ref.watch(activeMealWaitClockProvider).value ?? clock.now()
        : now;
    bool waitsForExtendedCarbs(domain.Meal meal) =>
        meal.status == 'bolused-waiting' &&
        mealWaitHeldByExtendedCarbs(waitState, meal.id, waitNow);
    bool readsRequest(domain.Meal meal) =>
        meal.status == 'waiting-for-bolus' || meal.status == 'eating-extra';
    // A request still loading, or failing after an earlier value, is unknown,
    // not absent: it would otherwise read as the first request and offer a
    // continuation that must fail.
    final nextSteps = {
      for (final meal in activeMeals)
        meal.id: !readsRequest(meal) || addOnRequests[meal.id] is AsyncData
            ? mealNextStep(
                status: meal.status ?? 'planned',
                request: addOnProgress[meal.id],
                waitingForExtraBolus: waitingForExtraBolus(meal),
                calculatorEntrySeen:
                    meal.status == 'waiting-for-bolus' &&
                    calculatorEntries?.contains(meal.id) == true,
                waitHeldByExtendedCarbs: waitsForExtendedCarbs(meal),
                firstRequest: firstRequests?[meal.id],
              )
            : addOnRequests[meal.id]!.hasError
            ? const MealNextStep(MealNextAction.check)
            : null,
    };

    /// eCarbs still to enter while the ordinary carbs are covered.
    int? skippableExtendedCarbs(domain.Meal meal) {
      final step = nextSteps[meal.id];
      return step != null && step.canSkipExtendedCarbs
          ? step.extendedCarbs
          : null;
    }

    bool calculatorEntryRecorded(domain.Meal meal) =>
        nextSteps[meal.id]?.action == MealNextAction.confirmCalculatorEntry;

    final extendedCarbSuggestions = {
      if (controller.canControlMeal)
        for (final meal in activeMeals)
          if (nextSteps[meal.id]?.extendedCarbsPending == true ||
              (meal.status == 'bolused-waiting' &&
                  waitState?.mealId == meal.id &&
                  waitState?.waitingForExtendedCarbs == true))
            if (ref
                    .watch(mealExtendedCarbChoicesProvider(meal.id))
                    .asData
                    ?.value
                case final choices?)
              if (suggestMealExtendedCarb(choices) case final entry?)
                meal.id: (choices: choices, entry: entry),
    };

    String statusLabel(domain.Meal meal) {
      final step = nextSteps[meal.id];
      if (step != null &&
          step.extendedCarbsPending &&
          !step.bolusPending &&
          (meal.status == 'waiting-for-bolus' || waitingForExtraBolus(meal))) {
        return lang.mealProgressNowWaitingForExtendedCarbs;
      }
      return mealStatusLabel(
        waitingForExtraBolus(meal)
            ? 'waiting-for-bolus'
            : meal.status ?? 'planned',
      );
    }

    Future<void> openExistingActions(domain.Meal meal) async {
      if (!controller.canControlMeal) return;
      final result = await showMealStatusDialog(context: context, meal: meal);
      if (result != null && context.mounted) {
        await handleMealStatusDialogResult(
          context: context,
          ref: ref,
          meal: meal,
          result: result,
        );
      }
    }

    VoidCallback? deleteAction(domain.Meal meal) =>
        parentModeEnabled && controller.permissions.canDeleteMeal
        ? () => deleteDashboardMeal(context: context, ref: ref, meal: meal)
        : null;

    Future<void> continueAfterBolusConfirmation(
      int mealId,
      Future<bool> Function(DatabaseImpl) advance,
    ) async {
      final notifications = ref.read(notificationsControllerUiProvider);
      final router = ref.read(appEventRouterProvider);
      final messenger = ScaffoldMessenger.of(context);
      final db = ref.read(databaseProvider);
      try {
        final pending = await readPendingFirstExtendedCarbs(mealId);
        if (!context.mounted) return;
        if (pending != null && !await confirmSkipExtendedCarbs(context)) return;
        if (!context.mounted) return;
        final advanced = await db.transaction(() async {
          final current = await readPendingFirstExtendedCarbs(mealId);
          if (current != null &&
              (current.openedAt != pending?.openedAt ||
                  current.event.extendedCarbs !=
                      pending?.event.extendedCarbs)) {
            return false;
          }
          if (!await advance(db)) return false;
          if (current != null) {
            await db.mealDao.skipFirstRequestExtendedCarbs(
              mealId,
              current.event.extendedCarbs,
            );
          }
          return true;
        });
        if (advanced) {
          router.send(MealBolusContinuedManually(mealId));
          await notifications.cancelNotification(
            NotificationKey(
              type: NotificationEventType.mealSuggestion,
              entityId: mealId,
            ),
          );
          return;
        }
      } catch (_) {}
      if (context.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(lang.mealLinkCalculatorEntryFailed)),
        );
      }
    }

    Future<void> confirmManualContinuation(int mealId) async {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 360),
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 24,
          ),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          titleTextStyle: Theme.of(dialog).textTheme.titleMedium,
          title: Text(lang.mealProgressContinueWithoutBolusLinkTitle),
          contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          contentTextStyle: Theme.of(dialog).textTheme.bodyMedium,
          content: Text(lang.mealProgressContinueWithoutBolusLinkBody),
          actionsPadding: const EdgeInsets.fromLTRB(12, 0, 16, 12),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(lang.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(lang.mealProgressContinueWithoutBolusLinkConfirm),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      await continueAfterBolusConfirmation(
        mealId,
        (db) => continueMealWithoutBolusLink(db, mealId),
      );
    }

    /// The child names the AAPS calculator entry that covered the meal.
    Future<void> linkExistingEntry(int mealId) async {
      final choice = await pickMealCalculatorEntry(context, mealId);
      if (choice == null || !context.mounted) return;
      final wizard = choice.wizard;
      if (wizard == null) {
        await confirmManualContinuation(mealId);
        return;
      }
      await continueAfterBolusConfirmation(
        mealId,
        (db) async =>
            await linkCalculatorEntryAndContinue(db, mealId, wizard) ==
            MealCalculatorEntryLinkResult.linked,
      );
      if (context.mounted) {
        ref.invalidate(mealCalculatorEntryCandidatesProvider(mealId));
      }
    }

    Future<void> linkExistingExtendedCarbs(
      int mealId, {
      ({MealExtendedCarbChoices choices, ExtendedCarb entry})? suggestion,
    }) async {
      final db = ref.read(databaseProvider);
      final messenger = ScaffoldMessenger.of(context);
      try {
        final choices =
            suggestion?.choices ??
            await readMealExtendedCarbChoices(db, mealId);
        if (!context.mounted) return;
        if (choices != null) {
          final entry =
              suggestion?.entry ?? await pickMealExtendedCarb(context, choices);
          if (entry == null || !context.mounted) return;
          if (await linkMealExtendedCarb(db, mealId, choices.request, entry)) {
            if (context.mounted) {
              ref.invalidate(mealExtendedCarbChoicesProvider(mealId));
            }
            return;
          }
        }
      } catch (_) {}
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(lang.mealLinkCalculatorEntryFailed)),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: DashboardMealSections(
        now: now,
        model: sections,
        activeCard: (meal) => ActiveMealProgressCard(
          key: ValueKey('active-meal-${meal.id}'),
          permissions: controller.permissions,
          name: mealDisplayName(meal.name),
          quickMeal: isQuickMealName(meal.name),
          status: statusLabel(meal),
          schedule: mealScheduleLabel(context, meal.plannedAt, now),
          steps: MealProgressSteps(plan: progressPlans[meal.id]!),
          treatmentSurplus: treatmentSurpluses?.contains(meal.id) == true,
          bolusWarnings: bolusWarnings[meal.id]!,
          bolusRecordLabels: aapsBolusLabels[meal.id]!,
          nextStep: switch (nextSteps[meal.id]) {
            final step?
                when mealNextStepTitle(step) != null ||
                    extendedCarbSuggestions.containsKey(meal.id) =>
              MealNextStepPanel(
                step: step,
                title:
                    !step.bolusPending &&
                        extendedCarbSuggestions.containsKey(meal.id)
                    ? lang.mealReviewDetectedExtendedCarbs
                    : null,
                prompt: switch (extendedCarbSuggestions[meal.id]) {
                  final suggestion? => MealExtendedCarbPrompt(
                    entry: suggestion.entry,
                    onAccept: () => linkExistingExtendedCarbs(
                      meal.id,
                      suggestion: suggestion,
                    ),
                  ),
                  null => null,
                },
                note: step.waitsForAaps && sections.planned.isNotEmpty
                    ? lang.mealNextStepBlocksNextMeal
                    : null,
                // The ways out of the step, visible instead of hidden behind
                // a long press on the main button.
                actions: !controller.canControlMeal
                    ? const []
                    : [
                        if (step.extendedCarbsPending)
                          MealNextStepAction(
                            icon: Icons.link_rounded,
                            label: lang.mealLinkExtendedCarbsAction,
                            onPressed: () => linkExistingExtendedCarbs(meal.id),
                          ),
                        if (skippableExtendedCarbs(meal) case final grams?)
                          MealNextStepAction(
                            label: meal.status == 'eating-extra'
                                ? lang.mealSkipExtendedCarbsConfirm
                                : lang.mealFinishWithoutExtendedCarbs,
                            onPressed: () =>
                                confirmFinishMealWithoutExtendedCarbs(
                                  context: context,
                                  ref: ref,
                                  mealId: meal.id,
                                  grams: grams,
                                  requestedAt:
                                      addOnProgress[meal.id]!.requestedAt,
                                  keepEating: meal.status == 'eating-extra',
                                ),
                          ),
                        if (step.canStartEatingWithoutExtendedCarbs)
                          MealNextStepAction(
                            label: lang.mealStartEatingWithoutExtendedCarbs,
                            onPressed: () =>
                                confirmStartEatingWithoutExtendedCarbs(
                                  context: context,
                                  ref: ref,
                                  mealId: meal.id,
                                ),
                          ),
                        if (step.canContinueWithoutLink &&
                            !calculatorEntryRecorded(meal))
                          MealNextStepAction(
                            icon: Icons.link_rounded,
                            label: lang.mealLinkCalculatorEntryAction,
                            onPressed: () => linkExistingEntry(meal.id),
                          ),
                      ],
              ),
            _ => null,
          },
          progressAction:
              controller.canControlMeal && meal.status == 'eating-extra'
              ? ActiveMealAddOnBolusAction(mealId: meal.id)
              : null,
          // While eCarbs hold the wait, starting to eat needs the explicit
          // skip below, so no main button promises it.
          actionLabel: waitsForExtendedCarbs(meal)
              ? null
              : meal.status == 'bolused-waiting'
              ? lang.mealStatusStartEating
              : meal.status == 'waiting-for-bolus'
              ? calculatorEntryRecorded(meal)
                    ? lang.mealLinkCalculatorEntryMain
                    : lang.mealProgressOpenCalculator
              : lang.mealStatusAte,
          onAction:
              !controller.canControlMeal ||
                  waitingForExtraBolus(meal) ||
                  waitsForExtendedCarbs(meal)
              ? null
              : () async {
                  if (mealStatusesStartingEating.contains(meal.status) ||
                      meal.status == 'eating-extra') {
                    openMealCompletion(context, mealId: meal.id);
                  } else if (meal.status == 'waiting-for-bolus') {
                    if (calculatorEntryRecorded(meal)) {
                      await linkExistingEntry(meal.id);
                      return;
                    }
                    try {
                      await openAapsAfterBolusStatusUpdateIfNeeded(
                        context: context,
                        ref: ref,
                        meal: meal,
                        status: 'waiting-for-bolus',
                      );
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(lang.aapsOpenFailed)),
                        );
                      }
                    }
                  } else {
                    openExistingActions(meal);
                  }
                },
          addFoodLabel: lang.mealAddOnAction,
          onAddFood:
              controller.canControlMeal &&
                  mealStatusesStartingEating.contains(meal.status) &&
                  addOnProgress[meal.id]?.additionalServing != true
              ? () => openMealAddOn(context: context, ref: ref, meal: meal)
              : null,
          onInterrupt: !controller.canControlMeal
              ? null
              : () => showMealInterruptionDialog(
                  context: context,
                  ref: ref,
                  meal: meal,
                ),
          onDelete: deleteAction(meal),
          footer: controller.canControlMeal && meal.status == 'bolused-waiting'
              ? ActiveMealWaitFooter(meal: meal)
              : null,
        ),
        summaryCard: (meal) => MealScheduleTile(
          meal: meal,
          enabled: true,
          showDate: true,
          onOpen: controller.canControlMeal
              ? () => openMealCompletion(context, mealId: meal.id)
              : null,
          onDelete: deleteAction(meal),
        ),
        plannedCard: (meal) => MealScheduleTile(
          meal: meal,
          enabled: blockingMeal == null || blockingMeal.id == meal.id,
          onOpen: controller.canControlMeal
              ? () => openExistingActions(meal)
              : null,
          cardDetails: ChildMealDecisionMealAction(mealId: meal.id),
          onDelete: deleteAction(meal),
        ),
      ),
    );
  }
}

domain.Meal? firstMealBlockingActivation(Iterable<domain.Meal> meals) {
  for (final meal in meals) {
    if (mealStatusBlocksAnotherMealActivation(meal.status)) return meal;
  }
  return null;
}
