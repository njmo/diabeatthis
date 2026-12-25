import 'package:flutter/material.dart';

import '../../l10n/language.dart';
import '../../meal/meal_next_step.dart';

/// The title of a step that waits on AAPS or needs a check; the remaining
/// steps are named by the card's main button.
String? mealNextStepTitle(MealNextStep? step) => switch (step?.action) {
  MealNextAction.enterCalculator when step!.carbsPartlyEntered =>
    lang.mealNextStepEnterRemainingCarbs(step.carbs!),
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
/// grams as small icon chips (green with a tick once AAPS shows them), and
/// the step's ways out in one row below. Insulin never appears here: the app
/// does not recommend doses.
class MealNextStepPanel extends StatelessWidget {
  const MealNextStepPanel({
    super.key,
    required this.step,
    this.title,
    this.prompt,
    this.note,
    this.actions = const [],
  });

  final MealNextStep step;
  final String? title;
  final Widget? prompt;

  /// Why the step matters beyond this meal, e.g. that it holds the next one.
  final String? note;
  final List<Widget> actions;

  static const _accent = Color(0xFF00A3FF);
  static const _caution = Color(0xFFFF9500);
  static const _done = Color(0xFF16A34A);

  /// Indent that lines the rows below up with the title, past the icon.
  static const _indent = 30.0;

  @override
  Widget build(BuildContext context) {
    final title = this.title ?? mealNextStepTitle(step);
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
      if (step.enteredCarbs case final grams?)
        _AmountChip.carbs(grams, entered: true),
      if (step.enteredExtendedCarbs case final grams?)
        _AmountChip.extendedCarbs(grams, entered: true),
      if (step.carbs case final grams? when grams > 0)
        _AmountChip.carbs(grams, entered: false, color: color),
      if (step.extendedCarbs case final grams? when grams > 0)
        _AmountChip.extendedCarbs(grams, entered: false, color: color),
    ];

    return Container(
      key: const ValueKey('meal-next-step'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(_icon(step.action), size: 13, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: textColor,
                  ),
                ),
              ),
            ],
          ),
          if (detail != null)
            Padding(
              padding: const EdgeInsets.only(left: _indent, top: 2),
              child: Text(
                detail,
                style: TextStyle(fontSize: 12, color: mutedColor),
              ),
            ),
          if (amounts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: _indent, top: 6),
              child: Wrap(spacing: 5, runSpacing: 5, children: amounts),
            ),
          if (prompt case final prompt?)
            Padding(
              padding: const EdgeInsets.only(left: _indent, top: 8),
              child: prompt,
            ),
          if (actions.isNotEmpty || note != null)
            Padding(
              // The text buttons carry their own small inset.
              padding: const EdgeInsets.only(left: _indent - 4, top: 2),
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ...actions,
                  if (note case final note?)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline_rounded,
                            size: 13,
                            color: mutedColor,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            note,
                            style: TextStyle(fontSize: 11.5, color: mutedColor),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static IconData _icon(MealNextAction action) => switch (action) {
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
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
    );
    final text = Text(label);
    return icon == null
        ? TextButton(style: style, onPressed: onPressed, child: text)
        : TextButton.icon(
            style: style,
            onPressed: onPressed,
            icon: Icon(icon, size: 15),
            label: text,
          );
  }
}

/// Grams as an icon chip: an ear of grain for carbs, the same with a clock
/// for eCarbs. The tooltip names the amount in full for anyone unsure.
class _AmountChip extends StatelessWidget {
  const _AmountChip.carbs(this.grams, {required this.entered, this.color})
    : extended = false;

  const _AmountChip.extendedCarbs(
    this.grams, {
    required this.entered,
    this.color,
  }) : extended = true;

  final int grams;
  final bool extended;
  final bool entered;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tint = entered
        ? MealNextStepPanel._done
        : color ?? MealNextStepPanel._accent;
    final amount = extended
        ? lang.mealNextStepExtendedCarbs(grams)
        : lang.mealNextStepCarbs(grams);
    final background = isDark ? const Color(0xFF0F172A) : Colors.white;
    return Tooltip(
      message: entered ? lang.mealNextStepEnteredInAaps(amount) : amount,
      triggerMode: TooltipTriggerMode.tap,
      excludeFromSemantics: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: entered
              ? tint.withValues(alpha: isDark ? 0.2 : 0.1)
              : background,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tint.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _GrainIcon(color: tint, background: background, clock: extended),
            const SizedBox(width: 3),
            Text(
              lang.mealNextStepGrams(grams),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tint,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (entered) ...[
              const SizedBox(width: 3),
              Icon(Icons.check_rounded, size: 13, color: tint),
            ],
          ],
        ),
      ),
    );
  }
}

class _GrainIcon extends StatelessWidget {
  const _GrainIcon({
    required this.color,
    required this.background,
    required this.clock,
  });

  final Color color;
  final Color background;
  final bool clock;

  @override
  Widget build(BuildContext context) {
    final grain = Icon(Icons.grass_rounded, size: 14, color: color);
    if (!clock) return grain;
    return SizedBox(
      width: 18,
      height: 14,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(left: 0, top: 0, child: grain),
          Positioned(
            right: -1,
            bottom: -2,
            child: Container(
              decoration: BoxDecoration(
                color: background,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.schedule_rounded, size: 9, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
