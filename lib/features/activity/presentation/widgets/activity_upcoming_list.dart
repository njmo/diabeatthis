import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/presentation/widgets/activity_occurrence_view.dart';
import '../../../../common/presentation/widgets/activity_upcoming_sessions_view.dart';
import '../../../../common/presentation/widgets/upcoming_activities_controller.dart';
import '../../../../common/widgets/date_time_picker.dart';
import '../../../../common/widgets/responsive_bottom_sheet.dart';
import '../../../../core/domain/model/upcoming_activity.dart';
import '../../../dashboard/presentation/widgets/dashboard_activity_sheet.dart';
import '../../data/mappers/activity_draft_mapper.dart';
import '../../data/providers/activity_provider.dart';
import '../../data/services/activity_schedule_service.dart';
import '../../data/services/save_activity_action.dart';

class ActivityUpcomingList extends ConsumerStatefulWidget {
  const ActivityUpcomingList({super.key});
  @override
  ConsumerState<ActivityUpcomingList> createState() =>
      ActivityUpcomingListState();
}

class ActivityUpcomingListState extends ConsumerState<ActivityUpcomingList> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) {
        perform(() => ref.read(activityScheduleServiceProvider).refresh());
      }
    });
  }

  Future<void> perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.activityScheduleSaveFailed)),
        );
      }
    }
  }

  Future<void> recordHistory(UpcomingActivity row) => perform(() async {
    final activity = await ref.read(
      getActivityByIdProvider(row.activityId).future,
    );
    if (!mounted || activity == null) return;
    final action = await showResponsiveBottomSheet<DashboardActivityAction>(
      context: context,
      isScrollControlled: true,
      builder: (_) => DashboardActivitySheet(
        initialActivity: activity.toDraft(),
        initialMode: ActivityEntryMode.historical,
        initialStart: DateTime.fromMillisecondsSinceEpoch(row.startedAt),
        initialDuration: row.durationMinutes,
        lockMode: true,
      ),
    );
    if (action == null || !mounted) return;
    await ref
        .read(activityScheduleServiceProvider)
        .recordOccurrenceHistory(
          row.id,
          saveActivity: (_) => saveActivityAction(ref, action),
        );
  });

  @override
  Widget build(BuildContext context) {
    final rows = ref.watch(localUpcomingActivitiesProvider);
    final service = ref.read(activityScheduleServiceProvider);
    return rows.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) =>
          Center(child: Text(context.lang.activityScheduleSaveFailed)),
      data: (rows) {
        final now = clock.now();
        final controller = UpcomingActivitiesController(
          ref.watch(permissionsProvider),
          now,
        );
        final visible = controller.visible(rows);
        return ActivityUpcomingSessionsView(
          emptyLabel: context.lang.activityUpcomingEmpty,
          entries: visible
              .map(
                (row) => ActivityOccurrenceView(
                  startedAt: row.startedAt,
                  originalStartedAt: row.originalStartedAt,
                  durationMinutes: row.durationMinutes,
                  status: row.status,
                  recurring: row.recurring,
                  name: row.name ?? context.lang.activityTitle,
                  onConfirm: !controller.canManage(row.status, row.startedAt)
                      ? null
                      : () => perform(() async {
                          await service.changeOccurrence(
                            row.id,
                            ActivityOccurrenceChange.confirm,
                            expectedStartedAt: row.startedAt,
                            expectedRevision: row.notificationRevision,
                          );
                        }),
                  onSkip: !controller.canManage(row.status, row.startedAt)
                      ? null
                      : () => perform(() async {
                          await service.changeOccurrence(
                            row.id,
                            ActivityOccurrenceChange.skip,
                            expectedStartedAt: row.startedAt,
                            expectedRevision: row.notificationRevision,
                          );
                        }),
                  onMove: !controller.canManage(row.status, row.startedAt)
                      ? null
                      : () => perform(() async {
                          final date = await showDateTimePicker(
                            context: context,
                            initialDate: DateTime.fromMillisecondsSinceEpoch(
                              row.startedAt,
                            ),
                          );
                          if (date != null) {
                            await service.changeOccurrence(
                              row.id,
                              ActivityOccurrenceChange.move,
                              start: date,
                              expectedStartedAt: row.startedAt,
                              expectedRevision: row.notificationRevision,
                            );
                          }
                        }),
                  onHistory:
                      controller.canRecordHistory(row.status, row.startedAt)
                      ? () => recordHistory(row)
                      : null,
                  onDelete:
                      controller.permissions.canDeleteActivityOccurrence &&
                          (row.startedAt > now.millisecondsSinceEpoch ||
                              row.activityLogId == null)
                      ? () => perform(
                          () => service.removeOccurrence(
                            row.id,
                            expectedStartedAt: row.startedAt,
                            expectedRevision: row.notificationRevision,
                          ),
                        )
                      : null,
                ),
              )
              .toList(),
        );
      },
    );
  }
}
