import 'package:flutter/material.dart';

import '../../../features/day_analysis/domain/models/day_context.dart';
import '../../l10n/language.dart';
import '../../widgets/data_warning_indicator.dart';

class _TimelineItem {
  final DateTime time;
  final String title;
  final String? subtitle;
  final IconData icon;
  final Color color;

  const _TimelineItem({
    required this.time,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
  });
}

class DayTreatmentTimeline extends StatelessWidget {
  const DayTreatmentTimeline({super.key, required this.day});
  final DayContext day;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;

    final cardBg = isDark ? const Color(0xFF1E293B) : Colors.white;
    final borderColor = isDark
        ? const Color(0xFF334155)
        : const Color(0xFFE2E8F0);
    final numColor = isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
    final mutedColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);

    Widget buildTimelineNode({
      required String time,
      required String title,
      required String? subtitle,
      required IconData icon,
      required Color iconColor,
      bool isLast = false,
    }) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                    border: Border.all(color: iconColor.withValues(alpha: 0.4)),
                  ),
                  child: Icon(icon, size: 16, color: iconColor),
                ),
                if (!isLast)
                  Expanded(child: Container(width: 2, color: borderColor)),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          time,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: primary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: numColor,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(fontSize: 12, color: mutedColor),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final events = <_TimelineItem>[];

    if (day.wizards != null && day.wizards!.isNotEmpty) {
      for (final w in day.wizards!) {
        final time = w.date ?? w.createdAt;
        final carbs = w.carbs;
        final insulin = w.insulin;
        final parts = <String>[];
        if (carbs > 0) parts.add('${carbs.toStringAsFixed(0)} g');
        if (insulin > 0) {
          parts.add(
            '${lang.dayTimelineSuggestedBolus}: ${insulin.toStringAsFixed(1)} U',
          );
        }
        if (w.glucose > 0) {
          parts.add('${lang.dayTimelineGlucose}: ${w.glucose} mg/dL');
        }
        if (w.notes != null && w.notes!.isNotEmpty) parts.add(w.notes!);

        events.add(
          _TimelineItem(
            time: time,
            title: lang.historyBolusWizard,
            subtitle: parts.isNotEmpty ? parts.join(' · ') : null,
            icon: Icons.calculate_outlined,
            color: const Color(0xFFF59E0B),
          ),
        );
      }
    }

    if (day.carbEntries != null && day.carbEntries!.isNotEmpty) {
      for (final treat in day.carbEntries!) {
        final isDuplicate = events.any(
          (e) => (e.time.difference(treat.createdAt).inMinutes).abs() < 2,
        );
        if (!isDuplicate && treat.carbs > 0) {
          events.add(
            _TimelineItem(
              time: treat.createdAt,
              title: lang.dayTimelineCarbEntry,
              subtitle: '${treat.carbs} g',
              icon: Icons.restaurant_outlined,
              color: const Color(0xFF10B981),
            ),
          );
        }
      }
    }

    if (day.lowTreatments != null && day.lowTreatments!.isNotEmpty) {
      for (final lt in day.lowTreatments!) {
        final carbs = lt.historicalCarbs ?? lt.netCarbsGrams;
        events.add(
          _TimelineItem(
            time: lt.eatenAt,
            title: lang.lowTreatmentMealName,
            subtitle: carbs == null ? null : '${carbs.toStringAsFixed(0)} g',
            icon: Icons.medical_services_outlined,
            color: const Color(0xFFEF4444),
          ),
        );
      }
    }

    events.sort((a, b) => a.time.compareTo(b.time));
    final hasTreatmentsFailure = day.failedSources.contains(
      DayDataSource.treatments,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: borderColor),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.wb_sunny_outlined, size: 18, color: primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      lang.dayTimelineTitle,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: numColor,
                      ),
                    ),
                  ),
                  if (hasTreatmentsFailure)
                    DataWarningIndicator(
                      message: lang.dayTimelineTreatmentsUnavailable,
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (hasTreatmentsFailure && events.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: Text(
                      lang.dayTimelineTreatmentsUnavailable,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: mutedColor,
                      ),
                    ),
                  ),
                )
              else if (events.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(
                          Icons.event_note_outlined,
                          size: 28,
                          color: mutedColor.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          lang.dayTimelineEmpty,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: mutedColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                ...List.generate(events.length, (index) {
                  final e = events[index];
                  final timeStr =
                      '${e.time.hour.toString().padLeft(2, '0')}:${e.time.minute.toString().padLeft(2, '0')}';
                  return buildTimelineNode(
                    time: timeStr,
                    title: e.title,
                    subtitle: e.subtitle,
                    icon: e.icon,
                    iconColor: e.color,
                    isLast: index == events.length - 1,
                  );
                }),
            ],
          ),
        ),
      ],
    );
  }
}
