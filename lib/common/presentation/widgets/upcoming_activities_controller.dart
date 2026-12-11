import '../../../core/domain/model/upcoming_activity.dart';
import '../../app_mode/application_permissions.dart';
import '../../planning/is_upcoming_activity_occurrence.dart';

class UpcomingActivitiesController {
  const UpcomingActivitiesController(this.permissions, this.now);

  final ApplicationPermissions permissions;
  final DateTime now;

  List<UpcomingActivity> visible(Iterable<UpcomingActivity> occurrences) =>
      occurrences
          .where(
            (entry) => isUpcomingActivityOccurrence(
              status: entry.status,
              startedAt: entry.startedAt,
              now: now,
            ),
          )
          .toList()
        ..sort((a, b) => a.startedAt.compareTo(b.startedAt));

  bool canManage(String status, int startedAt) =>
      permissions.canManageActivityOccurrence &&
      const {'pending', 'planned'}.contains(status) &&
      startedAt > now.millisecondsSinceEpoch;

  bool canRecordHistory(String status, int startedAt) =>
      permissions.canLogActivity &&
      canRecordMissedActivityOccurrence(
        status: status,
        startedAt: startedAt,
        now: now,
      );
}
