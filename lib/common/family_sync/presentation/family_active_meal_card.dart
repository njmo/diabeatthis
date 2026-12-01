import 'package:flutter/material.dart';

import '../../../features/meals/presentation/widgets/meal_details/meal_detail_formatters.dart';
import '../../../features/meals/presentation/widgets/meal_progress/meal_schedule_labels.dart';
import '../../meal/meal_add_on_progress.dart';
import '../../meal/meal_decision.dart';
import '../../meal/meal_display_name.dart';
import '../../meal/meal_progress_plan.dart';
import '../../widgets/meal_progress/active_meal_progress_card.dart';
import '../../widgets/meal_progress/meal_progress_steps.dart';

class FamilyActiveMealCard extends StatelessWidget {
  const FamilyActiveMealCard({
    super.key,
    required this.name,
    required this.status,
    required this.now,
    this.plannedAt,
    this.addOn,
    this.treatmentSurplus = false,
    this.decision,
    this.decisionLoading = false,
    this.history = const [],
    this.decisionAction,
    this.onOpen,
    this.monitoring = false,
  });

  final String name;
  final String status;
  final DateTime now;
  final DateTime? plannedAt;
  final MealAddOnProgress? addOn;
  final bool treatmentSurplus;
  final MealDecision? decision;

  /// The caregiver decision is still loading; guessing the stages from
  /// history could briefly show a wait that was never chosen.
  final bool decisionLoading;
  final Iterable<String> history;
  final Widget? decisionAction;
  final VoidCallback? onOpen;
  final bool monitoring;

  @override
  Widget build(BuildContext context) {
    final schedule = mealScheduleLabel(context, plannedAt, now);
    final progress = status == 'eating-extra' && addOn == null
        ? const MealProgressPlan(
            stages: [MealProgressStage.extra],
            currentIndex: 0,
          )
        : mealProgressPlanForStatus(
            status,
            decision: decision,
            history: history,
            mirroredAddOn: addOn,
          );
    final statusText = mealStatusLabel(
      status == 'eating-extra' &&
              progress.currentStage == MealProgressStage.bolus
          ? 'waiting-for-bolus'
          : status,
    );

    return ActiveMealProgressCard(
      name: mealDisplayName(name),
      status: statusText,
      schedule: schedule,
      steps: decisionLoading
          ? const SizedBox.shrink()
          : MealProgressSteps(plan: progress),
      treatmentSurplus: treatmentSurplus,
      monitoring: monitoring,
      onOpen: onOpen,
      footer: decisionAction,
    );
  }
}
