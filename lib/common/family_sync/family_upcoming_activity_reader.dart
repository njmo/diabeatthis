import '../../core/domain/model/upcoming_activity.dart';
import 'family_planning_controller.dart';

Iterable<UpcomingActivity> readFamilyUpcomingActivities(
  FamilyPlanningController family,
  DateTime now,
) sync* {
  final nowMillis = now.millisecondsSinceEpoch;
  for (final row in family.ofKind('activityOccurrences')) {
    final payload = row['payload'] as Map;
    final logId = payload['activity_log_id'] as int?;
    final log = family.rows['activityLogs/$logId']?['payload'] as Map?;
    if (log != null &&
        (log['ended_at'] != null || (log['started_at'] as int) <= nowMillis)) {
      continue;
    }
    final id = payload['id'] as int;
    final activityId = payload['activity_id'] as int;
    final activity = family.rows['activities/$activityId']?['payload'] as Map?;
    final reschedule =
        family.rows['activityOccurrenceReschedules/$id']?['payload'] as Map?;
    yield (
      id: id,
      activityId: activityId,
      startedAt: payload['started_at'] as int,
      status: payload['status'] as String,
      recurring: payload['schedule_id'] != null,
      durationMinutes: payload['duration_minutes'] as int?,
      originalStartedAt: reschedule?['original_started_at'] as int?,
      activityLogId: logId,
      notificationRevision: reschedule?['notification_revision'] as int? ?? 0,
      name: activity?['name'] as String?,
    );
  }
}
