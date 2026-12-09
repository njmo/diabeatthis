import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/providers/app_event_router_provider.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/notifications/meal_completion_notification_cleanup.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../foreground/event/internal/meal_bolus_continued_manually.dart';

/// After eating, with carbs covered, the meal waits only for eCarbs. The child
/// may finish it without them after an explicit confirmation; the meal keeps
/// the skipped grams so its details show that eCarbs were not given.
Future<void> confirmFinishMealWithoutExtendedCarbs({
  required BuildContext context,
  required WidgetRef ref,
  required int mealId,
  required int grams,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(lang.mealFinishWithoutExtendedCarbsTitle),
      content: Text(lang.mealFinishWithoutExtendedCarbsBody(grams)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(lang.commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(lang.mealFinishWithoutExtendedCarbs),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final router = ref.read(appEventRouterProvider);
  final cleanup = ref.read(mealCompletionNotificationCleanupProvider);
  final finished = await ref
      .read(databaseProvider)
      .mealDao
      .skipPendingExtendedCarbs(mealId);
  if (!finished) {
    messenger.showSnackBar(
      SnackBar(content: Text(lang.mealFinishWithoutExtendedCarbsFailed)),
    );
    return;
  }
  // The monitor closes the calculator request and stops waiting for eCarbs;
  // the eCarbs instruction must not stay visible after the decision.
  router.send(MealBolusContinuedManually(mealId));
  await cleanup.call(mealId, requiresBolus: false);
}
