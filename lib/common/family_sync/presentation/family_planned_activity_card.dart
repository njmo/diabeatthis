import 'package:flutter/material.dart';

import '../../l10n/language.dart';
import '../../presentation/widgets/activity_occurrence_view.dart';
import 'family_plan_execution_label.dart';

class FamilyPlannedActivityCard extends StatelessWidget {
  const FamilyPlannedActivityCard({
    super.key,
    required this.startedAt,
    required this.status,
    required this.recurring,
    this.durationMinutes,
    required this.name,
    required this.locked,
    this.originalStartedAt,
    this.onConfirm,
    this.monitoring = false,
    this.requestStatusLabel,
    this.onRetry,
    this.onMove,
    this.onSkip,
    this.onHistory,
  });
  final int startedAt;
  final String status;
  final bool recurring;
  final int? durationMinutes;
  final int? originalStartedAt;
  final String name;
  final bool locked;
  final bool monitoring;
  final String? requestStatusLabel;
  final VoidCallback? onRetry;
  final VoidCallback? onConfirm;
  final VoidCallback? onMove;
  final VoidCallback? onSkip;
  final VoidCallback? onHistory;
  @override
  Widget build(BuildContext context) {
    final canChangeTime =
        !locked && !monitoring && const {'pending', 'planned'}.contains(status);
    return ActivityOccurrenceView(
      onRetry: onRetry,
      startedAt: startedAt,
      originalStartedAt: originalStartedAt,
      durationMinutes: durationMinutes,
      status: status,
      recurring: recurring,
      name: name,
      statusLabel: monitoring
          ? context.lang.familyPlanMonitoring
          : requestStatusLabel ??
                (locked
                    ? context.lang.familyPlanPending
                    : familyPlanExecutionLabel(context, status)),
      onConfirm: locked || monitoring ? null : onConfirm,
      onHistory: locked || monitoring ? null : onHistory,
      onSkip: canChangeTime ? onSkip : null,
      onMove: canChangeTime ? onMove : null,
    );
  }
}
