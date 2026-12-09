import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/meal/meal_add_on_bolus_context.dart';
import '../../../../common/meal/meal_completion_request_event.dart';
import '../../../../common/platform/aaps_suggestion_prompt.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../../meal_advisor/data/providers/extended_carbs_schedule_settings_provider.dart';
import '../../../meal_advisor/data/providers/get_meal_activity_advice_use_case_provider.dart';
import '../../../meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';

/// The instruction for the meal's open add-on or completion request, built as
/// the meal monitor builds it, so reopening AAPS cannot replace its request.
Future<AapsBolusSuggestionNotificationEvent?> mealRequestEvent(
  WidgetRef ref, {
  required int mealId,
  String? mealName,
  required MealAddOnBolusContext request,
}) async => mealCompletionRequestEvent(
  mealId: mealId,
  mealName: mealName,
  request: request,
  configuredSchedule:
      !request.extendedCarbsConfirmed && request.requestedExtendedCarbs > 0
      ? await ref.read(extendedCarbsScheduleSettingsProvider.future)
      : const ExtendedCarbsScheduleSettings.defaults(),
  activityDoseSuggestion: request.requestedCarbs > 0
      ? await ref.read(getMealActivityAdviceUseCaseProvider)(mealId: mealId)
      : null,
);

/// Opens AAPS for the meal's open request: [request] when given, otherwise
/// the one saved with the meal. The request is read again just before AAPS
/// opens: one that ended meanwhile opens nothing, and one that changed opens
/// in its current state. Returns false when the meal has none.
Future<bool> openMealRequestInAaps({
  required BuildContext context,
  required WidgetRef ref,
  required int mealId,
  String? mealName,
  MealAddOnBolusContext? request,
}) async {
  Future<MealAddOnBolusContext?> saved() async => MealAddOnBolusContext.decode(
    (await ref.read(databaseProvider).mealDao.getMealById(mealId))
        ?.addOnBolusContext,
  );
  request ??= await saved();
  if (request == null) return false;
  var shown = request;
  // Built from a request that stayed the same while it was being built.
  for (var attempt = 0; attempt < 3; attempt++) {
    final event = await mealRequestEvent(
      ref,
      mealId: mealId,
      mealName: mealName,
      request: shown,
    );
    final current = await saved();
    if (current?.requestedAt != request.requestedAt) break;
    if (current!.encode() != shown.encode()) {
      shown = current;
      continue;
    }
    if (event != null && context.mounted) {
      await openAapsWithSuggestionNotification(
        context: context,
        ref: ref,
        event: event,
      );
    }
    break;
  }
  return true;
}
