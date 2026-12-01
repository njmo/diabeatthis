import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../features/activity/data/models/activity_log_summary_data.dart';
import '../../../features/dashboard/data/providers/time_now_provider.dart';
import '../../../features/dashboard/presentation/widgets/dashboard_activity_card.dart';
import '../../l10n/language.dart';
import '../../presentation/widgets/activity_log_card.dart';

class FamilyActivityLogCard extends ConsumerWidget {
  const FamilyActivityLogCard({super.key, required this.activity, this.onOpen});
  final ActivityLogSummaryData activity;
  final VoidCallback? onOpen;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (activity.endedAt == null) {
      return DashboardActivityCard(
        activity: activity,
        now: ref.watch(timeNowProvider).value ?? DateTime.now(),
        canControlActivity: false,
        canStopTarget: false,
        trailing: onOpen == null
            ? null
            : IconButton(
                tooltip: context.lang.activityDetailsTitle,
                icon: const Icon(Icons.open_in_new_rounded),
                onPressed: onOpen,
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            DateFormat.yMd(
              context.lang.localeName,
            ).format(activity.startedAt.toLocal()),
          ),
        ),
        ActivityLogCard(
          name: activity.activityName,
          startedAt: activity.startedAt,
          endedAt: activity.endedAt,
          onTap: onOpen,
          notes: activity.notes,
        ),
      ],
    );
  }
}
