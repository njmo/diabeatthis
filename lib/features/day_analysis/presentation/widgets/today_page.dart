import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/presentation/day/dashboard_day_view.dart';
import '../../../../common/presentation/day/day_history_content.dart';
import '../../data/providers/day_context_provider.dart';
import '../../data/providers/day_meal_review_provider.dart';
import 'day_activity_card.dart';
import 'day_ai_button.dart';
import 'day_meals_card.dart';
import 'day_review_section.dart';

class TodayPage extends ConsumerStatefulWidget {
  const TodayPage({
    super.key,
    this.onDateSelected,
    this.initialDate,
    this.todayOverride,
    this.summary,
    this.onSummaryRefresh,
  });

  final DateTime? todayOverride;
  final Widget Function(DateTime date)? summary;
  final Future<void> Function()? onSummaryRefresh;
  final ValueChanged<DateTime?>? onDateSelected;
  final DateTime? initialDate;

  @override
  ConsumerState<TodayPage> createState() => TodayPageState();
}

class TodayPageState extends ConsumerState<TodayPage> {
  DateTime? selectedDate;
  @override
  void initState() {
    super.initState();
    selectedDate = widget.initialDate;
  }

  @override
  void didUpdateWidget(covariant TodayPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.summary != null && oldWidget.initialDate != widget.initialDate) {
      selectedDate = widget.initialDate;
    }
  }

  void selectDate(DateTime? date) {
    setState(() => selectedDate = date);
    widget.onDateSelected?.call(date);
  }

  @override
  Widget build(BuildContext context) {
    final today =
        widget.todayOverride ?? DateUtils.dateOnly(clock.now().toLocal());
    final date = selectedDate ?? today;
    final summary = widget.summary;
    final refreshSummary = widget.onSummaryRefresh;
    if (summary != null && refreshSummary != null) {
      return DashboardDayView(
        date: date,
        today: today,
        onSelected: selectDate,
        onRefresh: refreshSummary,
        child: DashboardDayList(
          key: ValueKey(date),
          onRefresh: refreshSummary,
          bottomPadding: 112,
          children: [summary(date)],
        ),
      );
    }
    final provider = selectedDate == null
        ? dayContextProvider
        : dayContextForDateProvider(selectedDate);
    final state = ref.watch(provider);
    final lang = context.lang;
    final canReview = ref.watch(permissionsProvider).canReviewDay;
    Future<void> refresh() async {
      ref.invalidate(provider);
      if (canReview) {
        ref.invalidate(dayMealReviewProvider(selectedDate ?? today));
        ref.invalidate(dayMealCandidatesProvider(selectedDate ?? today));
      }
      try {
        await ref.read(provider.future);
      } catch (_) {
        /* Rendered below. */
      }
    }

    return DashboardDayView(
      date: date,
      today: today,
      onSelected: selectDate,
      onRefresh: state.isLoading ? null : refresh,
      actions: [if (canReview) DayAiButton(date: selectedDate ?? today)],
      child: state.when(
        skipLoadingOnRefresh: false,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(child: Text(lang.daySourceUnavailable)),
        data: (day) => DashboardDayList(
          key: ValueKey(day.start),
          onRefresh: refresh,
          bottomPadding: 24,
          children: DayHistoryContent.sections(
            day,
            localSections: [
              DayMealsCard(day: day),
              if (canReview) DayReviewSection(date: day.start),
              DayActivityCard(activities: day.activities),
            ],
          ),
        ),
      ),
    );
  }
}
