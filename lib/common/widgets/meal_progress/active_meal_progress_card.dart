import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_mode/application_permissions.dart';
import '../../l10n/language.dart';
import 'meal_treatment_surplus_warning.dart';

class ActiveMealProgressCard extends StatelessWidget {
  const ActiveMealProgressCard({
    super.key,
    required this.name,
    required this.status,
    required this.schedule,
    required this.steps,
    this.actionLabel,
    this.onAction,
    this.onActionLongPress,
    this.onInterrupt,
    this.onOpen,
    this.monitoring = false,
    this.quickMeal = false,
    this.footer,
    this.onDelete,
    this.onEarlierFinished,
    this.onAddFood,
    this.addFoodLabel,
    this.progressAction,
    this.treatmentSurplus = false,
    this.permissions,
    this.bolusWarnings = const [],
    this.bolusRecordLabels = const [],
    this.nextStep,
    this.nextStepNote,
  });

  final String name;
  final String status;
  final String schedule;
  final Widget steps;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onActionLongPress;
  final VoidCallback? onInterrupt;
  final VoidCallback? onOpen;
  final bool monitoring;
  final bool quickMeal;
  final Widget? footer;
  final VoidCallback? onDelete;
  final VoidCallback? onEarlierFinished;
  final VoidCallback? onAddFood;
  final String? addFoodLabel;
  final Widget? progressAction;
  final bool treatmentSurplus;
  final ApplicationPermissions? permissions;
  final List<String> bolusWarnings;
  final List<String> bolusRecordLabels;

  /// What the child does next, when the main button does not say it.
  final String? nextStep;

  /// Why the step matters beyond this meal, e.g. that it holds the next one.
  final String? nextStepNote;

  @override
  Widget build(BuildContext context) {
    if (permissions case final permissions?) {
      return _buildCard(
        context,
        control: permissions.canControlMeal,
        canDelete: permissions.canDeleteMeal,
      );
    }
    final hasControlActions =
        onAction != null ||
        onInterrupt != null ||
        onAddFood != null ||
        onEarlierFinished != null ||
        progressAction != null;
    if (!hasControlActions && onDelete == null) {
      return _buildCard(context, control: false, canDelete: false);
    }
    return Consumer(
      builder: (context, ref, _) {
        final permissions = ref.watch(permissionsProvider);
        return _buildCard(
          context,
          control: permissions.canControlMeal,
          canDelete: permissions.canDeleteMeal,
        );
      },
    );
  }

  Widget _buildCard(
    BuildContext context, {
    required bool control,
    required bool canDelete,
  }) {
    final actionLabel = this.actionLabel;
    final onAction = control && actionLabel != null ? this.onAction : null;
    final onAddFood = control ? this.onAddFood : null;
    final onEarlierFinished = control ? this.onEarlierFinished : null;
    final progressAction = control ? this.progressAction : null;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF1E293B) : Colors.white;
    final borderColor = isDark
        ? const Color(0xFF334155)
        : const Color(0xFFE2E8F0);
    final numColor = isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
    final mutedColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: cardBg,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        onTap: onOpen,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Nagłówek: Chip statusu + harmonogram + przyciski
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color:
                          (quickMeal
                                  ? const Color(0xFFFF9500)
                                  : const Color(0xFF00A3FF))
                              .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      quickMeal ? lang.mealProgressQuickMeal : status,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: quickMeal
                            ? const Color(0xFFFF9500)
                            : const Color(0xFF00A3FF),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      schedule,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: mutedColor,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (monitoring)
                    Tooltip(
                      message: lang.uiMonitoringActive,
                      child: Icon(
                        Icons.monitor_heart_outlined,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  if (onOpen != null)
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: mutedColor,
                    ),
                  if (canDelete && onDelete != null)
                    IconButton(
                      tooltip: lang.commonDelete,
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      color: mutedColor,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                    ),
                  if (control && onInterrupt != null)
                    IconButton(
                      tooltip: lang.mealProgressInterrupt,
                      onPressed: onInterrupt,
                      icon: const Icon(Icons.close, size: 18),
                      color: mutedColor,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              // Nazwa posiłku
              Text(
                name,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: numColor,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (quickMeal) ...[
                const SizedBox(height: 2),
                Text(
                  status,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: mutedColor,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              // Paski kroków (steps)
              steps,
              if (nextStep case final nextStep?) ...[
                const SizedBox(height: 8),
                Text(
                  nextStep,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: numColor,
                  ),
                ),
              ],
              if (nextStepNote case final note?) ...[
                const SizedBox(height: 4),
                Text(note, style: TextStyle(fontSize: 12, color: mutedColor)),
              ],
              if (treatmentSurplus) ...[
                const SizedBox(height: 8),
                const MealTreatmentSurplusWarning(),
              ],
              for (final label in bolusRecordLabels) ...[
                const SizedBox(height: 8),
                Text(label, style: TextStyle(fontSize: 12, color: mutedColor)),
              ],
              for (final message in bolusWarnings) ...[
                const SizedBox(height: 8),
                MealTreatmentSurplusWarning(message: message),
              ],
              if (progressAction != null) ...[
                const SizedBox(height: 8),
                progressAction,
              ],
              if ((onAction != null && actionLabel != null) ||
                  onAddFood != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (onAction != null && actionLabel != null)
                      Expanded(
                        flex: 7,
                        child: SizedBox(
                          height: 38,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF00A3FF),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: onAction,
                            onLongPress: onActionLongPress,
                            child: Text(
                              actionLabel,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (onAddFood != null) ...[
                      if (onAction != null) const SizedBox(width: 8),
                      Expanded(
                        flex: 4,
                        child: SizedBox(
                          height: 38,
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: isDark
                                  ? const Color(0xFFF8FAFC)
                                  : const Color(0xFF0F172A),
                              side: BorderSide(color: borderColor),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: onAddFood,
                            child: Text(
                              addFoodLabel ?? lang.mealProgressAddFood,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (onEarlierFinished != null) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onEarlierFinished,
                    child: Text(
                      lang.mealEatingFinishedEarlier,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: mutedColor,
                      ),
                    ),
                  ),
                ),
              ],
              if (footer != null) ...[const SizedBox(height: 8), footer!],
            ],
          ),
        ),
      ),
    );
  }
}
