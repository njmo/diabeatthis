import 'package:flutter/material.dart';

import '../../../features/day_analysis/domain/models/day_context.dart';
import 'day_history_statistics.dart';
import 'day_treatment_timeline.dart';

class DayHistoryContent extends StatelessWidget {
  const DayHistoryContent({super.key, required this.day});

  final DayContext day;

  static List<Widget> sections(
    DayContext day, {
    List<Widget> localSections = const [],
  }) => [
    DayHistoryStatistics(day: day),
    ...localSections,
    const SizedBox(height: 12),
    DayTreatmentTimeline(day: day),
  ];

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: sections(day),
  );
}
