import 'dart:async';

import '../../../../../common/events/data/notification/meal_suggestion_response_event.dart';
import '../../../../../common/meal/meal_extended_carbs.dart';
import '../../../../../common/notifications/meal_notification_cancellation.dart';
import '../../../../../common/nutrition/stable_macro_ceil.dart';
import '../../../../../core/domain/model/bolus_wizard.dart';
import '../../../../../core/domain/model/meal.dart';
import '../../../../../core/domain/model/meal_macro_summary.dart';
import '../../../../../core/drift/providers/database_provider.dart';
import '../../../../../core/logger/logger.dart';
import '../../../../../core/notifications/base/notifications_controller.dart';
import '../../../../../core/notifications/domain/events/meal_suggestion_notification.dart';
import '../../../../../features/dashboard/data/providers/meal_advisor_result_provider.dart';
import '../../../../../features/dashboard/data/utils/meal_advisor.dart';
import '../../../../../features/meal_advisor/data/providers/get_meal_activity_advice_use_case_provider.dart';
import '../../../../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import '../../../../../features/meals/data/providers/meal_ingredients_list_provider.dart';
import '../../../../event/internal/treatment_available_event.dart';
import '../../../../event/model/foreground_event.dart';
import '../../../base/runtime_context.dart';

class BolusReminderSuggestion {
  const BolusReminderSuggestion({
    required this.carbs,
    required this.extendedCarbs,
    required this.extendedCarbsDeliveryMode,
    required this.extendedCarbsDelayMinutes,
    required this.extendedCarbsDurationMinutes,
  });

  final int carbs;
  final int extendedCarbs;
  final ExtendedCarbsDeliveryMode extendedCarbsDeliveryMode;
  final int extendedCarbsDelayMinutes;
  final int extendedCarbsDurationMinutes;
}

class BolusReminderHelper with Logging {
  static const reminderInterval = Duration(minutes: 5);

  Future<BolusReminderSuggestion> resolveMealBolusSuggestion(
    RuntimeContext runtimeContext,
    Meal meal, {
    bool consumed = false,
    MealAdvice? advice,
  }) async {
    final consumedProvider = mealMacronutrientsConsumedSummaryProvider(meal.id);
    // Standalone in-memory meals can supply accepted carbs without owning a DB.
    // Persisted workflows always resolve both nutrients from the latest rows.
    final resolveConsumed =
        consumed &&
        (meal.carbs == null ||
            runtimeContext.container.read(databaseProvider.exists) ||
            runtimeContext.container.read(consumedProvider.exists));
    final consumedMacros = resolveConsumed
        ? await runtimeContext.container.refresh(consumedProvider.future)
        : null;
    final carbs = resolveConsumed
        ? _netCarbs(consumedMacros).ceilMacro()
        : consumed && meal.carbs != null
        ? meal.carbs!
        : await resolveMealNetCarbs(runtimeContext, meal);
    if (advice == null) {
      try {
        advice = await runtimeContext.container.read(
          getMealAdviceProvider(meal).future,
        );
      } catch (e, st) {
        logE(
          "Could not load meal advice while resolving bolus reminder",
          error: e,
          stackTrace: st,
        );
      }
    }
    final extendedCarbs = advice?.extendedCarbs;
    final plannedMacros =
        !consumed &&
            advice?.source == 'caregiver' &&
            extendedCarbs?.shouldSuggest != true
        ? await runtimeContext.container.read(
            mealMacronutrientsSummaryProvider(meal.id).future,
          )
        : null;
    final scheduleSettings =
        extendedCarbs?.scheduleSettings ??
        const ExtendedCarbsScheduleSettings.defaults();

    return BolusReminderSuggestion(
      carbs: carbs,
      extendedCarbs: consumed
          ? mealExtendedCarbsFromMacros(consumedMacros)
          : plannedMacros != null
          ? mealExtendedCarbsFromMacros(plannedMacros)
          : extendedCarbs?.grams ?? 0,
      extendedCarbsDeliveryMode: scheduleSettings.deliveryMode,
      extendedCarbsDelayMinutes: scheduleSettings.delayMinutes,
      extendedCarbsDurationMinutes: scheduleSettings.durationMinutes,
    );
  }

  Future<int> resolveMealNetCarbs(
    RuntimeContext runtimeContext,
    Meal meal, {
    bool consumed = false,
  }) async {
    final mealCarbs = meal.carbs;
    // In-memory callers may already supply an explicitly accepted amount.
    // Persisted meals omit it and resolve their latest consumed rows below.
    if (mealCarbs != null && mealCarbs > 0) {
      return mealCarbs.ceilMacro();
    }

    final summary = consumed
        ? await runtimeContext.container.refresh(
            mealMacronutrientsConsumedSummaryProvider(meal.id).future,
          )
        : await runtimeContext.container.read(
            mealMacronutrientsSummaryProvider(meal.id).future,
          );
    return _netCarbs(summary).ceilMacro();
  }

  Future<int> resolveAddOnNetCarbs(
    RuntimeContext runtimeContext,
    int mealId,
  ) async {
    final plannedSummary = await runtimeContext.container.read(
      mealMacronutrientsSummaryProvider(mealId).future,
    );
    final consumedSummary = await runtimeContext.container.read(
      mealMacronutrientsConsumedSummaryProvider(mealId).future,
    );
    final addOnNetCarbs = stableMacroDifference(
      _netCarbs(consumedSummary),
      _netCarbs(plannedSummary),
    );
    if (addOnNetCarbs <= 0) {
      return 0;
    }
    return addOnNetCarbs.ceilMacro();
  }

  Future<bool> remindUntilBolusRecorded(
    RuntimeContext runtimeContext,
    NotificationsController notificationProvider,
    int mealId, {
    required int carbs,
    int extendedCarbs = 0,
    bool extendedCarbsAreAdditional = false,
    DateTime? openMealRequestAt,
    ExtendedCarbsDeliveryMode extendedCarbsDeliveryMode =
        ExtendedCarbsDeliveryMode.extendedCarbs,
    int extendedCarbsDelayMinutes = 45,
    int extendedCarbsDurationMinutes = 120,
    bool isAddOn = false,
    FutureOr<void> Function(BolusWizard)? onBolusRecorded,
    void Function()? ensureActive,
    bool Function(BolusWizard)? acceptsBolus,
  }) async {
    while (true) {
      ensureActive?.call();
      logI("Cancelling previous notifications before showing bolus reminder");
      await notificationProvider.cancelMealNotifications(mealId);
      ensureActive?.call();

      final activityDoseSuggestion = carbs > 0
          ? await runtimeContext.container.read(
              getMealActivityAdviceUseCaseProvider,
            )(mealId: mealId)
          : null;
      ensureActive?.call();
      logI("User should bolus after eating, showing notification");
      await notificationProvider.show(
        MealSuggestionNotificationEvent(
          mealId: mealId,
          activityDoseSuggestion: activityDoseSuggestion,
          decision: MealDecision.bolus,
          carbs: carbs,
          extendedCarbs: extendedCarbs,
          extendedCarbsAreAdditional: extendedCarbsAreAdditional,
          openMealRequestAt: openMealRequestAt,
          extendedCarbsDeliveryMode: extendedCarbsDeliveryMode,
          extendedCarbsDelayMinutes: extendedCarbsDelayMinutes,
          extendedCarbsDurationMinutes: extendedCarbsDurationMinutes,
          minutes: 0,
          isAddOn: isAddOn,
        ),
      );
      ensureActive?.call();

      logI("Notification shown, waiting for user response or calculator");
      final result = await _waitForBolusReminderResult(
        runtimeContext,
        mealId,
        acceptsBolus,
      );

      if (result == null) {
        logI("Bolus reminder timed out, showing it again");
        continue;
      }

      if (result is TreatmentAvailableEvent<BolusWizard>) {
        ensureActive?.call();
        await onBolusRecorded?.call(result.data);
        ensureActive?.call();
        logI(
          "Calculator response available, cancelling notifications and marking meal as bolused",
        );
        await notificationProvider.cancelMealNotifications(mealId);
        return true;
      }

      final response = result as MealSuggestionResponseEvent;
      logI("Got response from user");

      var delay = reminderInterval;
      var shouldContinue = true;

      response.when(
        agree: (int mealId, _) {
          logI("User agreed to bolus");
        },
        skip: (int mealId, _) {
          logI("User skipped meal suggestion");
          shouldContinue = false;
        },
        snooze: (int mealId, _, String input) {
          logI("User snoozed meal suggestion");
          delay = Duration(
            minutes: int.tryParse(input) ?? reminderInterval.inMinutes,
          );
        },
        empty: (int mealId, _) {
          logI("User clicked on notification probably by mistake");
        },
      );

      if (!shouldContinue) {
        await notificationProvider.cancelMealNotifications(mealId);
        return false;
      }

      final bolusResponse = await runtimeContext
          .waitForEventWithTimeoutOrNull<TreatmentAvailableEvent<BolusWizard>>(
            delay,
            predicate: acceptsBolus == null
                ? null
                : (event) => acceptsBolus(event.data),
          );
      if (bolusResponse != null) {
        ensureActive?.call();
        await onBolusRecorded?.call(bolusResponse.data);
        ensureActive?.call();
        logI(
          "Calculator response available, cancelling notifications and marking meal as bolused",
        );
        await notificationProvider.cancelMealNotifications(mealId);
        return true;
      }

      logI("Calculator response missing after reminder delay, reminding again");
    }
  }

  Future<ForegroundEvent?> _waitForBolusReminderResult(
    RuntimeContext runtimeContext,
    int mealId,
    bool Function(BolusWizard)? acceptsBolus,
  ) async {
    final responseHandle = runtimeContext
        .eventWait<MealSuggestionResponseEvent>(
          predicate: (event) =>
              event.mealId == mealId && event.plannedAtMs == null,
        );
    final bolusHandle = runtimeContext
        .eventWait<TreatmentAvailableEvent<BolusWizard>>(
          predicate: acceptsBolus == null
              ? null
              : (event) => acceptsBolus(event.data),
        );
    final timeoutHandle = runtimeContext.durationWait(reminderInterval);

    return runtimeContext.any<ForegroundEvent?>([
      responseHandle.map<ForegroundEvent?>((event) => event),
      bolusHandle.map<ForegroundEvent?>((event) => event),
      timeoutHandle.map<ForegroundEvent?>((_) => null),
    ]);
  }

  double _netCarbs(MealMacroSummary? summary) {
    if (summary == null) {
      return 0;
    }
    return summary.netCarbsGrams;
  }
}
