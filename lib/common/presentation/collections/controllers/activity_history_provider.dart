import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../features/activity/data/models/activity_log_summary_data.dart';
import '../../../../features/activity/data/providers/activity_provider.dart';

typedef ActivityHistorySnapshot = ({
  List<ActivityLogSummaryData> items,
  bool loading,
  bool failed,
  void Function() retry,
});

typedef ActivityHistoryReader =
    ActivityHistorySnapshot Function(Ref ref, int? activityId);

/// Reads history without granting any mutations or navigation actions.
final activityHistoryReaderProvider = Provider<ActivityHistoryReader>(
  (ref) => _readDrift,
  dependencies: const [],
);

final activityHistoryProvider = Provider.autoDispose
    .family<ActivityHistorySnapshot, int?>(
      (ref, activityId) =>
          ref.watch(activityHistoryReaderProvider)(ref, activityId),
      dependencies: [activityHistoryReaderProvider],
    );

ActivityHistorySnapshot _readDrift(Ref ref, int? activityId) {
  final stream = activityLogListStreamProvider(activityId: activityId);
  final source = ref.watch(stream);
  return (
    items: source.value ?? const [],
    loading: source.isLoading,
    failed: source.hasError,
    retry: () => ref.invalidate(stream),
  );
}
