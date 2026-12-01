import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../../common/activity/watch_activity_start_boundary.dart';
import '../../../common/monitoring/effective_activity_duration.dart';
import '../database_impl.dart';

part 'activity_dao.g.dart';

typedef ActivityLogViewData = ({
  ActivityLogData log,
  ActivityData activity,
  ActivityOccurrenceData? occurrence,
});

@DriftAccessor(
  include: {
    '../schemas/tables/activity.drift',
    '../schemas/tables/activity_log.drift',
  },
)
class ActivityDao extends DatabaseAccessor<DatabaseImpl>
    with _$ActivityDaoMixin {
  ActivityDao(super.db);

  Future<ActivityData?> insertActivity(ActivityCompanion activity) async {
    return into(db.activity).insertReturningOrNull(activity);
  }

  Future<ActivityData> updateActivity(ActivityCompanion activity) async {
    await update(
      db.activity,
    ).replace(activity.copyWith(isSynced: const Value(false)));
    return getActivityById(activity.id.value);
  }

  Stream<List<ActivityData>> watchActivities({int? limit}) {
    final query = select(db.activity)
      ..orderBy([
        (activity) => OrderingTerm.asc(activity.name),
        (activity) => OrderingTerm.asc(activity.id),
      ]);
    if (limit != null) {
      query.limit(limit);
    }
    return query.watch();
  }

  Stream<List<ActivityLogViewData>> watchActivityLogViews({
    int? activityId,
    int? limit,
  }) {
    final query =
        select(db.activityLog).join([
          innerJoin(
            db.activity,
            db.activity.id.equalsExp(db.activityLog.activityId),
          ),
          leftOuterJoin(
            db.activityOccurrence,
            db.activityOccurrence.activityLogId.equalsExp(db.activityLog.id),
          ),
        ])..orderBy([
          OrderingTerm(
            expression: db.activityLog.startedAt,
            mode: OrderingMode.desc,
          ),
        ]);

    if (activityId != null) {
      query.where(db.activityLog.activityId.equals(activityId));
    }
    if (limit != null) {
      query.limit(limit);
    }

    return query.watch().map((rows) => rows.map(_activityLogViewData).toList());
  }

  Future<List<ActivityLogViewData>> getActivityLogsOverlapping(
    DateTime start,
    DateTime end,
  ) {
    final startMs = start.millisecondsSinceEpoch;
    final endMs = end.millisecondsSinceEpoch;
    final query =
        select(db.activityLog).join([
            innerJoin(
              db.activity,
              db.activity.id.equalsExp(db.activityLog.activityId),
            ),
            leftOuterJoin(
              db.activityOccurrence,
              db.activityOccurrence.activityLogId.equalsExp(db.activityLog.id),
            ),
          ])
          ..where(db.activityLog.startedAt.isSmallerThanValue(endMs))
          ..where(
            db.activityLog.endedAt.isNull() |
                db.activityLog.endedAt.isBiggerThanValue(startMs),
          )
          ..orderBy([OrderingTerm(expression: db.activityLog.startedAt)]);

    return query.get().then((rows) => rows.map(_activityLogViewData).toList());
  }

  Future<ActivityLogData> getActivityLogById(int id) {
    return (select(
      db.activityLog,
    )..where((tbl) => tbl.id.equals(id))).getSingle();
  }

  Future<ActivityLogData?> getActivityLogByIdOrNull(int id) {
    return (select(
      db.activityLog,
    )..where((tbl) => tbl.id.equals(id))).getSingleOrNull();
  }

  Future<ActivityLogData> insertActivityLog(
    ActivityLogCompanion activityLog,
  ) async {
    return into(db.activityLog).insertReturning(activityLog);
  }

  Future<bool> finishActivityLogIfOpen(
    int id,
    DateTime expectedStart,
    DateTime endedAt,
  ) async {
    if (!endedAt.isAfter(expectedStart)) return false;
    return transaction(() async {
      final count =
          await (update(db.activityLog)..where(
                (row) =>
                    row.id.equals(id) &
                    row.startedAt.equals(expectedStart.millisecondsSinceEpoch) &
                    row.endedAt.isNull(),
              ))
              .write(
                ActivityLogCompanion(
                  isSynced: const Value(false),
                  updatedAt: Value(_activityUpdateTimestamp()),
                  endedAt: Value(endedAt.millisecondsSinceEpoch),
                ),
              );
      if (count == 1) {
        await _closeActivityTargets(id, endedAt.millisecondsSinceEpoch);
      }
      return count == 1;
    });
  }

  Future<bool> updateCompletedActivityLogTimes({
    required int id,
    required DateTime expectedStart,
    required DateTime expectedEnd,
    required DateTime startedAt,
    required DateTime endedAt,
  }) async {
    if (!endedAt.isAfter(startedAt)) return false;
    return transaction(() async {
      final count =
          await (update(db.activityLog)..where(
                (row) =>
                    row.id.equals(id) &
                    row.startedAt.equals(expectedStart.millisecondsSinceEpoch) &
                    row.endedAt.equals(expectedEnd.millisecondsSinceEpoch),
              ))
              .write(
                ActivityLogCompanion(
                  startedAt: Value(startedAt.millisecondsSinceEpoch),
                  isSynced: const Value(false),
                  updatedAt: Value(_activityUpdateTimestamp()),
                  endedAt: Value(endedAt.millisecondsSinceEpoch),
                ),
              );
      if (count == 1) {
        await _closeActivityTargets(id, endedAt.millisecondsSinceEpoch);
      }
      return count == 1;
    });
  }

  Future<bool> updateCompletedActivitySummary({
    required int id,
    required String? intensity,
    required String? notes,
  }) async {
    final count =
        await (update(
          db.activityLog,
        )..where((row) => row.id.equals(id) & row.endedAt.isNotNull())).write(
          ActivityLogCompanion(
            intensity: Value(intensity),
            notes: Value(notes),
            isSynced: const Value(false),
            updatedAt: Value(_activityUpdateTimestamp()),
            summarizedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
    return count == 1;
  }

  Stream<List<ActivityLogViewData>> watchCompletedActivitySummaries() {
    final query =
        select(db.activityLog).join([
            innerJoin(
              db.activity,
              db.activity.id.equalsExp(db.activityLog.activityId),
            ),
            leftOuterJoin(
              db.activityOccurrence,
              db.activityOccurrence.activityLogId.equalsExp(db.activityLog.id),
            ),
          ])
          ..where(
            db.activityLog.endedAt.isNotNull() &
                db.activityLog.summaryDismissedAt.isNull(),
          )
          ..orderBy([OrderingTerm.desc(db.activityLog.endedAt)]);
    return query.watch().map((rows) => rows.map(_activityLogViewData).toList());
  }

  Future<bool> dismissActivitySummary(int id) async {
    final count =
        await (update(db.activityLog)..where(
              (row) =>
                  row.id.equals(id) &
                  row.endedAt.isNotNull() &
                  row.summarizedAt.isNotNull(),
            ))
            .write(
              ActivityLogCompanion(
                isSynced: const Value(false),
                updatedAt: Value(_activityUpdateTimestamp()),
                summaryDismissedAt: Value(
                  DateTime.now().millisecondsSinceEpoch,
                ),
              ),
            );
    return count == 1;
  }

  Future<int?> getScheduledDurationForLog(int activityLogId) async {
    return (await getOccurrenceForLog(activityLogId))?.durationMinutes;
  }

  Future<ActivityOccurrenceData?> getOccurrenceForLog(int activityLogId) {
    return (select(db.activityOccurrence)
          ..where((row) => row.activityLogId.equals(activityLogId))
          ..limit(1))
        .getSingleOrNull();
  }

  Future<int?> getEffectiveDurationForLog(
    int activityLogId,
    int? defaultDuration,
  ) async {
    final occurrence = await getOccurrenceForLog(activityLogId);
    return effectiveActivityDuration(
      activityDuration: defaultDuration,
      hasScheduledOccurrence: occurrence != null,
      occurrenceDuration: occurrence?.durationMinutes,
    );
  }

  Future<ActivityLogData?> getActiveActivityLogOrNull({DateTime? now}) {
    return (select(db.activityLog)
          ..where(
            (row) =>
                row.endedAt.isNull() &
                row.startedAt.isSmallerOrEqualValue(
                  (now ?? clock.now()).millisecondsSinceEpoch,
                ),
          )
          ..orderBy([(row) => OrderingTerm.asc(row.startedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  JoinedSelectStatement<HasResultSet, dynamic> openActivityLogViewsQuery() =>
      select(db.activityLog).join([
          innerJoin(
            db.activity,
            db.activity.id.equalsExp(db.activityLog.activityId),
          ),
          leftOuterJoin(
            db.activityOccurrence,
            db.activityOccurrence.activityLogId.equalsExp(db.activityLog.id),
          ),
        ])
        ..where(db.activityLog.endedAt.isNull())
        ..orderBy([OrderingTerm.asc(db.activityLog.startedAt)]);

  Future<ActivityLogViewData?> getActiveActivityLogView({DateTime? now}) async {
    final query = openActivityLogViewsQuery()
      ..where(
        db.activityLog.startedAt.isSmallerOrEqualValue(
          (now ?? clock.now()).millisecondsSinceEpoch,
        ),
      )
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : _activityLogViewData(row);
  }

  Future<ActivityLogViewData?> getPendingActivityLogView() async {
    final row = await (openActivityLogViewsQuery()..limit(1)).getSingleOrNull();
    return row == null ? null : _activityLogViewData(row);
  }

  Stream<ActivityLogViewData?> watchPendingActivityLogView() =>
      (openActivityLogViewsQuery()..limit(1)).watchSingleOrNull().map(
        (row) => row == null ? null : _activityLogViewData(row),
      );

  Stream<ActivityLogViewData?> watchActiveActivityLogView() =>
      watchActivityStartBoundary(
        source: openActivityLogViewsQuery().watch().map(
          (rows) => rows.map(_activityLogViewData).toList(),
        ),
        startedAt: (row) =>
            DateTime.fromMillisecondsSinceEpoch(row.log.startedAt),
      );

  Future<ActivityLogData?> getNearestActivityLog() {
    final query = select(db.activityLog)
      ..where((tbl) => tbl.endedAt.isNull())
      ..orderBy([(log) => OrderingTerm.asc(log.startedAt)])
      ..limit(1);

    return query.getSingleOrNull();
  }

  Stream<List<ActivityLogData>> getAllPendingActivityLogs() {
    final query = select(db.activityLog)
      ..where((tbl) => tbl.endedAt.isNull())
      ..orderBy([(log) => OrderingTerm.asc(log.startedAt)]);

    return query.watch();
  }

  ActivityLogViewData _activityLogViewData(TypedResult row) {
    return (
      log: row.readTable(db.activityLog),
      activity: row.readTable(db.activity),
      occurrence: row.readTableOrNull(db.activityOccurrence),
    );
  }

  Future<ActivityData> getActivityById(int id) {
    return (select(db.activity)..where((tbl) => tbl.id.equals(id))).getSingle();
  }

  Stream<ActivityData?> watchActivityById(int id) {
    return (select(
      db.activity,
    )..where((tbl) => tbl.id.equals(id))).watchSingleOrNull();
  }

  int _activityUpdateTimestamp() =>
      (clock.now().millisecondsSinceEpoch ~/ 1000) * 1000;

  Future<void> updateActivityLog(ActivityLogCompanion activityLog) =>
      transaction(() async {
        final existing = activityLog.id.present
            ? await getActivityLogByIdOrNull(activityLog.id.value)
            : null;
        final changes = existing == null
            ? activityLog
            : activityLog.copyWith(
                isSynced: const Value(false),
                updatedAt: Value(_activityUpdateTimestamp()),
              );
        await into(db.activityLog).insertOnConflictUpdate(changes);
        if (existing != null &&
            changes.endedAt.present &&
            changes.endedAt.value != null) {
          await _closeActivityTargets(existing.id, changes.endedAt.value!);
        }
      });

  Future<int> _closeActivityTargets(int id, int closedAt) =>
      (update(db.tempTargetOperation)..where(
            (row) =>
                row.kind.equals('start') &
                row.targetType.equals('activity') &
                row.entityId.equals(id) &
                row.closedAt.isNull(),
          ))
          .write(TempTargetOperationCompanion(closedAt: Value(closedAt)));

  Future<void> deleteActivity(int id) => transaction(() async {
    final logs = await (select(
      db.activityLog,
    )..where((row) => row.activityId.equals(id))).get();
    for (final row in logs) {
      await _deleteActivityLog(row);
    }
    await (delete(db.activity)..where((row) => row.id.equals(id))).go();
  });

  Future<void> _deleteActivityLog(ActivityLogData row) async {
    await _closeActivityTargets(
      row.id,
      row.endedAt ?? _activityUpdateTimestamp(),
    );
    await db.lowTreatmentContextDao.unlinkRelatedActivity(row.id);
    await (delete(
      db.activityLog,
    )..where((entry) => entry.id.equals(row.id))).go();
  }

  Future<void> removeActivityLog(ActivityLogCompanion companion) =>
      transaction(() async {
        final row = await getActivityLogByIdOrNull(companion.id.value);
        if (row != null) await _deleteActivityLog(row);
      });

  Future<bool> removeActivityLogIfOpen(int id, DateTime expectedStart) =>
      transaction(() async {
        final row = await getActivityLogByIdOrNull(id);
        if (row == null ||
            row.endedAt != null ||
            row.startedAt != expectedStart.millisecondsSinceEpoch) {
          return false;
        }
        await _deleteActivityLog(row);
        return true;
      });
}
