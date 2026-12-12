bool canRecordMissedActivityOccurrence({
  required String status,
  required int startedAt,
  required DateTime now,
}) =>
    status == 'missed' &&
    startedAt <= now.millisecondsSinceEpoch &&
    startedAt >= now.subtract(const Duration(days: 7)).millisecondsSinceEpoch;

/// Same visible window for local and caregiver upcoming-session lists.
bool isUpcomingActivityOccurrence({
  required String status,
  required int startedAt,
  required DateTime now,
}) =>
    status != 'deleted' &&
    status != 'recorded' &&
    (startedAt > now.millisecondsSinceEpoch ||
        canRecordMissedActivityOccurrence(
          status: status,
          startedAt: startedAt,
          now: now,
        ));
