import 'package:flutter/material.dart';

import '../../../day_analysis/presentation/widgets/today_page.dart';
import 'caregiver_day_summary.dart';

/// The Day tab shows factual summaries; record browsing belongs to History.
class CaregiverDayView extends StatelessWidget {
  const CaregiverDayView({
    super.key,
    required this.date,
    required this.today,
    required this.onDateSelected,
    required this.onRefresh,
    this.owner,
    this.source,
    this.revision = 0,
  });

  final DateTime date, today;
  final ValueChanged<DateTime?> onDateSelected;
  final Future<void> Function() onRefresh;
  final String? owner, source;
  final int revision;

  @override
  Widget build(BuildContext context) => TodayPage(
    initialDate: date,
    todayOverride: today,
    onDateSelected: onDateSelected,
    onSummaryRefresh: onRefresh,
    summary: (selected) => CaregiverDaySummary(
      date: selected,
      owner: owner,
      source: source,
      revision: revision,
    ),
  );
}
