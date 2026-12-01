import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/presentation/collections/views/activity_history.dart';
import '../../../../common/presentation/details/activity_definition_view.dart';
import '../../../../core/domain/model/activity.dart';
import '../../common/controllers/activity_actions_controller.dart';
import '../utils/delete_activity_history_entry.dart';
import 'activity_schedules_section.dart';
import 'activity_upcoming_list.dart';

class ActivityLogList extends ConsumerWidget {
  const ActivityLogList({super.key, this.activityId, this.definition});
  final Activity? definition;
  final int? activityId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actionPending = ref
        .watch(activityActionsControllerProvider)
        .isLoading;
    final canDelete = ref.watch(permissionsProvider).canDeleteActivityLog;
    final history = ActivityHistory(
      activityId: activityId,
      upcoming: definition == null ? (_) => const ActivityUpcomingList() : null,
      open: (item) =>
          context.router.push(routes.ActivityLogRoute(activityLogId: item.id)),
      delete: actionPending || !canDelete
          ? null
          : (item) async {
              await deleteActivityHistoryEntry(context, ref, item);
              return false;
            },
    );
    return SafeArea(
      bottom: false,
      top: false,
      child: definition == null
          ? history
          : ActivityDefinitionView(
              activity: definition!,
              logs: history,
              plans: ActivitySchedulesSection(activity: definition!),
            ),
    );
  }
}
