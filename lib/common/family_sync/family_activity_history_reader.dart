import '../../features/activity/data/models/activity_log_summary_data.dart';
import '../monitoring/effective_activity_duration.dart';
import '../presentation/collections/controllers/activity_history_provider.dart';
import 'family_planning_controller.dart';

ActivityHistoryReader familyActivityHistoryReader(
  FamilyPlanningController family, {
  bool Function()? isCurrent,
}) => (ref, activityId) {
  void refresh() => ref.invalidateSelf();
  family.addListener(refresh);
  ref.onDispose(() => family.removeListener(refresh));
  final current = isCurrent?.call() ?? true;
  return (
    items: current
        ? familyActivityHistory(family.rows.values, activityId: activityId)
        : const <ActivityLogSummaryData>[],
    loading: family.busy && family.rows.isEmpty,
    failed: family.failed,
    retry: family.refresh,
  );
};

List<ActivityLogSummaryData> familyActivityHistory(
  Iterable<Map<String, dynamic>> rows, {
  int? activityId,
}) {
  final activities = <int, Map>{};
  final occurrences = <int, Map>{};
  final logs = <Map>[];
  for (final row in rows) {
    if (row['deleted'] == true) continue;
    switch (row['kind']) {
      case 'activities':
        final payload = row['payload'] as Map;
        activities[payload['id'] as int] = payload;
      case 'activityOccurrences':
        final payload = row['payload'] as Map;
        final logId = payload['activity_log_id'] as int?;
        if (logId != null) occurrences.putIfAbsent(logId, () => payload);
      case 'activityLogs':
        final payload = row['payload'] as Map;
        if (activityId == null || payload['activity_id'] == activityId) {
          logs.add(payload);
        }
    }
  }
  return logs.map((log) {
    final id = log['id'] as int;
    final activityId = log['activity_id'] as int;
    return familyActivitySummary(
      log,
      definition: activities[activityId],
      occurrence: occurrences[id],
    );
  }).toList()..sort((a, b) => b.startedAt.compareTo(a.startedAt));
}

ActivityLogSummaryData familyActivitySummary(
  Map log, {
  required Map? definition,
  required Map? occurrence,
  String fallbackName = '—',
}) {
  DateTime? optionalDate(String key) => switch (log[key]) {
    final int time => DateTime.fromMillisecondsSinceEpoch(time),
    _ => null,
  };
  return ActivityLogSummaryData(
    id: log['id'] as int,
    activityId: log['activity_id'] as int,
    activityName: definition?['name'] as String? ?? fallbackName,
    startedAt: DateTime.fromMillisecondsSinceEpoch(log['started_at'] as int),
    endedAt: optionalDate('ended_at'),
    summarizedAt: optionalDate('summarized_at'),
    durationMinutes: effectiveActivityDuration(
      activityDuration: definition?['duration_minutes'] as int?,
      hasScheduledOccurrence: occurrence != null,
      occurrenceDuration: occurrence?['duration_minutes'] as int?,
    ),
    intensity: log['intensity'] as String?,
    notes: log['notes'] as String?,
  );
}
