import '../../../../features/activity/data/models/activity_log_summary_data.dart';
import '../../../app_mode/application_permissions.dart';
import '../../../history/history_day_group.dart';
import '../models/collection_state.dart';
import 'activity_history_provider.dart';
import 'collection_controller.dart';

class ActivityLogsController
    implements CollectionController<ActivityLogSummaryData> {
  const ActivityLogsController({
    required this.state,
    required this.open,
    required this.onLoadMore,
    required this.onRetry,
    required this.delete,
  });
  factory ActivityLogsController.history({
    required ActivityHistorySnapshot source,
    required ApplicationPermissions permissions,
    required int limit,
    required void Function() loadMore,
    required void Function(ActivityLogSummaryData)? open,
    required Future<bool> Function(ActivityLogSummaryData)? delete,
  }) => ActivityLogsController(
    state: CollectionState(
      items: source.items.take(limit).toList(),
      loading: source.loading,
      failed: source.failed,
      hasMore: source.items.length > limit,
    ),
    open: open,
    delete: permissions.canDeleteActivityLog ? delete : null,
    onLoadMore: loadMore,
    onRetry: source.retry,
  );

  List<HistoryDayGroup<ActivityLogSummaryData>> get days =>
      groupHistoryByDay(state.items, (item) => item.startedAt);

  @override
  final CollectionState<ActivityLogSummaryData> state;
  final void Function(ActivityLogSummaryData)? open;
  final Future<bool> Function(ActivityLogSummaryData)? delete;
  final void Function() onLoadMore;
  final void Function() onRetry;
  @override
  void loadMore() => onLoadMore();
  @override
  void retry() => onRetry();
}
