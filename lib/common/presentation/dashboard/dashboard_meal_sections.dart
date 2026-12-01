import 'package:flutter/material.dart';

import '../../../core/domain/model/meal.dart';
import '../../../features/dashboard/presentation/models/dashboard_meals_view_model.dart';
import '../../../features/meals/presentation/widgets/meal_progress/meal_schedule_labels.dart';
import '../../l10n/language.dart';
import '../../widgets/meal_progress/meal_progress_section_heading.dart';
import 'dashboard_spacing.dart';

class DashboardMealSections extends StatelessWidget {
  const DashboardMealSections({
    super.key,
    required this.now,
    required this.model,
    required this.activeCard,
    required this.summaryCard,
    required this.plannedCard,
    this.loading,
  });

  final DateTime now;
  final DashboardMealsViewModel model;
  final Widget? Function(Meal) activeCard;
  final Widget? Function(Meal) summaryCard;
  final Widget? Function(Meal) plannedCard;
  final Widget? loading;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final active = model.active.map(activeCard).whereType<Widget>().toList();
    final toSummarize = model.toSummarize
        .map(summaryCard)
        .whereType<Widget>()
        .toList();
    final planned = [
      for (final group in model.planned)
        (
          date: group.date,
          meals: group.meals.map(plannedCard).whereType<Widget>(),
        ),
      if (loading != null && model.planned.isEmpty)
        (date: DateUtils.dateOnly(now), meals: const <Widget>[]),
    ];
    return Padding(
      padding: DashboardSpacing.cards,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (active.isNotEmpty) ...[
            MealProgressSectionHeading(title: lang.mealProgressCurrent),
            ...active,
          ],
          if (toSummarize.isNotEmpty) ...[
            MealProgressSectionHeading(title: lang.mealProgressToSummarize),
            ...toSummarize,
          ],
          if (planned.isNotEmpty)
            MealProgressSectionHeading(title: lang.dashboardPlannedMealsTitle),
          for (final group in planned) ...[
            MealProgressSectionHeading(
              title: mealScheduleDateLabel(context, group.date, now),
              date: _fullDate(context, group.date),
            ),
            ...group.meals,
          ],
          if (loading != null) loading!,
        ],
      ),
    );
  }

  String? _fullDate(BuildContext context, DateTime? date) {
    if (date == null) return null;
    final full = mealScheduleFullDate(context, date);
    return mealScheduleDateLabel(context, date, now) == full ? null : full;
  }
}
