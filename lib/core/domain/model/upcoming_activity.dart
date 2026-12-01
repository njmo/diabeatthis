typedef UpcomingActivity = ({
  int id,
  int activityId,
  int startedAt,
  String status,
  bool recurring,
  int? durationMinutes,
  int? originalStartedAt,
  int? activityLogId,
  int notificationRevision,
  String? name,
});
