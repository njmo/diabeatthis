import 'package:flutter/material.dart';

import '../../l10n/language.dart';
import '../../meal/meal_next_step.dart';

/// The title of a step that waits on AAPS or needs a check; the remaining
/// steps are named by the card's main button.
String? mealNextStepTitle(MealNextStep? step) => switch (step?.action) {
  MealNextAction.enterCalculator => lang.mealNextStepEnterCalculator,
  MealNextAction.enterCarbs || MealNextAction.enterCarbsAndExtendedCarbs =>
    lang.mealNextStepEnterInCalculator,
  MealNextAction.enterExtendedCarbs => lang.mealNextStepEnterExtendedCarbs,
  MealNextAction.confirmCalculatorEntry =>
    lang.mealNextStepConfirmCalculatorEntry,
  MealNextAction.check => lang.mealNextStepCheck,
  _ => null,
};

/// What the child does next on the active meal card: one instruction, the
/// grams to type into AAPS, and the step's ways out right below it.
class MealNextStepPanel extends StatelessWidget {
  const MealNextStepPanel({
    super.key,
    required this.step,
    this.note,
    this.actions = const [],
  });

  final MealNextStep step;

  /// Why the step matters beyond this meal, e.g. that it holds the next one.
  final String? note;
  final List<Widget> actions;

  static const _accent = Color(0xFF00A3FF);
  static const _caution = Color(0xFFFF9500);

  @override
  Widget build(BuildContext context) {
    final title = mealNextStepTitle(step);
    if (title == null) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark
        ? const Color(0xFFF8FAFC)
        : const Color(0xFF0F172A);
    final mutedColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);
    final color = step.action == MealNextAction.check ? _caution : _accent;
    final detail = switch (step.action) {
      MealNextAction.confirmCalculatorEntry =>
        lang.mealNextStepConfirmCalculatorEntryDetail,
      MealNextAction.check => lang.mealNextStepCheckDetail,
      _ => null,
    };
    final amounts = [
      if (step.carbs case final grams? when grams > 0)
        _Amount(lang.mealNextStepCarbs(grams), color: color),
      if (step.extendedCarbs case final grams? when grams > 0)
        _Amount(lang.mealNextStepExtendedCarbs(grams), color: color),
    ];

    return Container(
      key: const ValueKey('meal-next-step'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(_icon(step.action), size: 17, color: color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 5),
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                        color: textColor,
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        detail,
                        style: TextStyle(fontSize: 12, color: mutedColor),
                      ),
                    ],
                    if (amounts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 6, runSpacing: 6, children: amounts),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (note case final note?) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.lock_clock_outlined, size: 14, color: mutedColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    note,
                    style: TextStyle(fontSize: 11.5, color: mutedColor),
                  ),
                ),
              ],
            ),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: color.withValues(alpha: 0.2)),
            const SizedBox(height: 2),
            for (final action in actions)
              Align(alignment: Alignment.centerLeft, child: action),
          ],
        ],
      ),
    );
  }

  static IconData _icon(MealNextAction action) => switch (action) {
    MealNextAction.enterExtendedCarbs => Icons.timelapse_rounded,
    MealNextAction.confirmCalculatorEntry => Icons.link_rounded,
    MealNextAction.check => Icons.help_outline_rounded,
    _ => Icons.calculate_outlined,
  };
}

/// A text button styled for the step panel's ways out.
class MealNextStepAction extends StatelessWidget {
  const MealNextStepAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: MealNextStepPanel._accent,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      minimumSize: const Size(0, 36),
      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    );
    final text = Text(label);
    return icon == null
        ? TextButton(style: style, onPressed: onPressed, child: text)
        : TextButton.icon(
            style: style,
            onPressed: onPressed,
            icon: Icon(icon, size: 16),
            label: text,
          );
  }
}

class _Amount extends StatelessWidget {
  const _Amount(this.label, {required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF0F172A)
          : Colors.white,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}
