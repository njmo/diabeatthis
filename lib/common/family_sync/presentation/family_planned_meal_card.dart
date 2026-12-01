import 'package:flutter/material.dart';

import '../../../core/domain/model/meal.dart';
import '../../../core/domain/model/meal_status_flow.dart';
import '../../../features/meals/presentation/widgets/meal_progress/meal_schedule_tile.dart';

import '../../l10n/language.dart';
import '../../presentation/widgets/meal_entry_card.dart';

class FamilyPlannedMealCard extends StatelessWidget {
  const FamilyPlannedMealCard({
    super.key,
    required this.meal,
    required this.locked,
    this.decisionAction,
    this.onOpen,
    this.monitoring = false,
    this.requestStatusLabel,
    this.onRetry,
    this.compact = false,
  });
  final Widget? decisionAction;
  final bool compact;
  final Meal meal;
  final bool locked;
  final bool monitoring;
  final String? requestStatusLabel;
  final VoidCallback? onRetry;
  final VoidCallback? onOpen;
  @override
  Widget build(BuildContext context) {
    final plannedAt = meal.plannedAt;
    final status = meal.status ?? 'planned';
    if (compact && onOpen != null) {
      return MealScheduleTile(
        meal: meal,
        enabled: true,
        onOpen: onOpen!,
        showDate: mealStatusReadyToSummarize(status),
        statusLabel:
            requestStatusLabel ??
            (locked && !monitoring ? context.lang.familyPlanPending : null),
        trailing: monitoring
            ? Tooltip(
                message: context.lang.uiMonitoringActive,
                child: Icon(
                  Icons.monitor_heart_outlined,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                  semanticLabel: context.lang.uiMonitoringActive,
                ),
              )
            : null,
        cardDetails: onRetry == null
            ? decisionAction
            : Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (decisionAction != null) decisionAction!,
                  TextButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(context.lang.familyPlanRetry),
                  ),
                ],
              ),
      );
    }
    final card = MealEntryCard(
      onRetry: onRetry,
      name: meal.name,
      status: status,
      plannedAt: plannedAt,
      statusLabel:
          requestStatusLabel ??
          (locked && !monitoring ? context.lang.familyPlanPending : null),
      onTap: onOpen,
      trailing: monitoring
          ? Tooltip(
              message: context.lang.uiMonitoringActive,
              child: Icon(
                Icons.monitor_heart_outlined,
                color: Theme.of(context).colorScheme.primary,
                semanticLabel: context.lang.uiMonitoringActive,
              ),
            )
          : null,
      additionalMetadata: [
        if (plannedAt == null) Text(context.lang.mealPlanWithoutHour),
        if (decisionAction != null) decisionAction!,
      ],
    );
    return monitoring || onOpen != null ? Card(child: card) : card;
  }
}
