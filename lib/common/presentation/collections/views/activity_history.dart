import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../features/activity/data/models/activity_log_summary_data.dart';
import '../../../../features/activity/data/providers/activity_provider.dart';
import '../../../app_mode/application_permissions.dart';
import '../../../routing/form_route_guard.dart';
import '../controllers/activity_history_provider.dart';
import '../controllers/activity_logs_controller.dart';
import 'activity_logs_view.dart';

class ActivityHistory extends HookConsumerWidget {
  const ActivityHistory({
    super.key,
    this.activityId,
    this.open,
    this.delete,
    this.header = const [],
    this.upcoming,
    this.routeGuard,
  });

  final int? activityId;
  final ValueChanged<ActivityLogSummaryData>? open;
  final Future<bool> Function(ActivityLogSummaryData)? delete;
  final List<Widget> header;
  final WidgetBuilder? upcoming;
  final FormRouteGuard? routeGuard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limit = useState(activityLogListPageSize);
    final source = ref.watch(activityHistoryProvider(activityId));
    final permissions = ref.watch(permissionsProvider);
    return ActivityLogsView(
      header: header,
      upcoming: upcoming,
      routeGuard: routeGuard,
      controller: ActivityLogsController.history(
        source: source,
        permissions: permissions,
        limit: limit.value,
        open: open,
        delete: delete,
        loadMore: () {
          if (source.items.length > limit.value) {
            limit.value += activityLogListPageSize;
          }
        },
      ),
    );
  }
}
