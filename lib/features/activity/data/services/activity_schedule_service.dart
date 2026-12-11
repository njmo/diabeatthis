import 'package:clock/clock.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/activity/insert_activity_session.dart';
import '../../../../common/notifications/scoped_notification_cancellation.dart';
import '../../../../core/domain/model/upcoming_activity.dart';
import '../../../../core/drift/database_impl.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../core/notifications/domain/models/notification_event_type.dart';
import '../../../../core/notifications/domain/models/notification_key.dart';
import '../../../../core/notifications/providers/notifications_controller_provider.dart';
import '../../domain/activity_schedule_time.dart';
import '../providers/activity_provider.dart';

final activityScheduleServiceProvider = Provider<ActivityScheduleService>(
  (ref) => ActivityScheduleService(
    ref.watch(databaseProvider),
    cancelConfirmation: (id) => ref
        .read(notificationsControllerForegroundProvider)
        .cancelNotification(
          NotificationKey(
            type: NotificationEventType.activitySchedule,
            entityId: id,
          ),
        ),
  ),
);

final activitySchedulesProvider = StreamProvider((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(
    db.activitySchedule,
  )..orderBy([(row) => OrderingTerm.asc(row.startMinute)])).watch();
});

final activityReschedulesProvider = StreamProvider(
  (ref) => ref
      .watch(databaseProvider)
      .select(ref.watch(databaseProvider).activityOccurrenceReschedule)
      .watch(),
);

final activityOccurrencesProvider = StreamProvider((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(
    db.activityOccurrence,
  )..orderBy([(row) => OrderingTerm.asc(row.startedAt)])).watch();
});

final localUpcomingActivitiesProvider =
    Provider.autoDispose<AsyncValue<List<UpcomingActivity>>>((ref) {
      final occurrences = ref.watch(activityOccurrencesProvider);
      final reschedules = {
        for (final row in ref.watch(activityReschedulesProvider).value ?? [])
          row.occurrenceId: row,
      };
      final names = {
        for (final row in ref.watch(activityListStreamProvider).value ?? [])
          row.id: row.name,
      };
      return occurrences.whenData(
        (rows) => [
          for (final row in rows)
            (
              id: row.id,
              activityId: row.activityId,
              startedAt: row.startedAt,
              status: row.status,
              recurring: row.scheduleId != null,
              durationMinutes: row.durationMinutes,
              originalStartedAt: reschedules[row.id]?.originalStartedAt,
              activityLogId: row.activityLogId,
              notificationRevision:
                  reschedules[row.id]?.notificationRevision ?? 0,
              name: names[row.activityId],
            ),
        ],
      );
    });

enum ActivityOccurrenceChange { confirm, skip, move }

class ActivityScheduleService {
  const ActivityScheduleService(this.db, {this.cancelConfirmation});
  final DatabaseImpl db;
  final Future<void> Function(int occurrenceId)? cancelConfirmation;

  Future<bool> changeOccurrence(
    int id,
    ActivityOccurrenceChange change, {
    DateTime? start,
    int? expectedStartedAt,
    int? expectedRevision,
  }) async {
    switch (change) {
      case ActivityOccurrenceChange.confirm:
        return await confirm(
              id,
              expectedStartedAt: expectedStartedAt,
              expectedRevision: expectedRevision,
            ) !=
            null;
      case ActivityOccurrenceChange.skip:
        return _skip(
          id,
          expectedStartedAt: expectedStartedAt,
          expectedRevision: expectedRevision,
        );
      case ActivityOccurrenceChange.move:
        if (start == null) throw ArgumentError.notNull('start');
        await move(
          id,
          start,
          expectedStartedAt: expectedStartedAt,
          expectedRevision: expectedRevision,
        );
        return true;
    }
  }

  Future<bool> recordOccurrenceHistory(
    int occurrenceId, {
    required Future<int?> Function(ActivityOccurrenceData) saveActivity,
  }) => db.transaction(() async {
    final current = await (db.select(
      db.activityOccurrence,
    )..where((row) => row.id.equals(occurrenceId))).getSingleOrNull();
    if (current == null ||
        current.activityLogId != null ||
        !['missed', 'pending'].contains(current.status)) {
      return false;
    }
    final logId = await saveActivity(current);
    if (logId == null) return false;
    await (db.update(
      db.activityOccurrence,
    )..where((row) => row.id.equals(occurrenceId))).write(
      ActivityOccurrenceCompanion(
        status: const Value('recorded'),
        activityLogId: Value(logId),
      ),
    );
    return true;
  });

  Future<int> save({
    int? id,
    required int activityId,
    required Set<int> weekdays,
    required int startMinute,
    required int? durationMinutes,
    required String mode,
    required DateTime validFrom,
    DateTime? validUntil,
    int previousDayMinute = 19 * 60,
  }) async {
    if (weekdays.isEmpty ||
        weekdays.any((day) => day < 1 || day > 7) ||
        (durationMinutes != null && durationMinutes <= 0) ||
        startMinute < 0 ||
        startMinute >= 1440 ||
        previousDayMinute < 0 ||
        previousDayMinute >= 1440 ||
        !['before', 'previous_day', 'automatic'].contains(mode) ||
        (validUntil != null && validUntil.isBefore(validFrom))) {
      throw ArgumentError('Invalid activity schedule');
    }
    return db.transaction(() async {
      if (id != null) await clearFuture(id);
      final days = weekdays.toList()..sort();
      final row = ActivityScheduleCompanion.insert(
        activityId: activityId,
        weekdays: days.join(','),
        startMinute: startMinute,
        durationMinutes: Value(durationMinutes),
        confirmationMode: mode,
        previousDayMinute: Value(previousDayMinute),
        validFrom: validFrom.millisecondsSinceEpoch,
        validUntil: Value(validUntil?.millisecondsSinceEpoch),
      );
      final savedId = id ?? await db.into(db.activitySchedule).insert(row);
      if (id != null) {
        await (db.update(
          db.activitySchedule,
        )..where((r) => r.id.equals(id))).write(row);
      }
      await refresh();
      return savedId;
    });
  }

  /// Replaces an existing recurring rule from now on and regenerates its
  /// future sessions. Execution history and current sessions are retained;
  /// the enabled flag is unchanged. Returns the IDs of removed future
  /// occurrences so callers can cancel their confirmation notifications.
  Future<List<int>> update(
    int id, {
    required Set<int> weekdays,
    required int startMinute,
    required int? durationMinutes,
    required String mode,
    required DateTime validFrom,
    DateTime? validUntil,
    int previousDayMinute = 19 * 60,
  }) async {
    final removed = await db.transaction(() async {
      final rule = await (db.select(
        db.activitySchedule,
      )..where((r) => r.id.equals(id))).getSingleOrNull();
      if (rule == null) throw StateError('Activity schedule missing');
      final affected =
          await (db.select(db.activityOccurrence)..where(
                (r) =>
                    r.scheduleId.equals(id) &
                    r.status.equals('deleted').not() &
                    r.startedAt.isBiggerThanValue(
                      clock.now().millisecondsSinceEpoch,
                    ),
              ))
              .get();
      await save(
        id: id,
        activityId: rule.activityId,
        weekdays: weekdays,
        startMinute: startMinute,
        durationMinutes: durationMinutes,
        mode: mode,
        previousDayMinute: previousDayMinute,
        validFrom: validFrom,
        validUntil: validUntil,
      );
      return [for (final row in affected) row.id];
    });
    for (final occurrenceId in removed) {
      await cancelConfirmation?.call(occurrenceId);
    }
    return removed;
  }

  Future<void> setEnabled(ActivityScheduleData rule, bool enabled) async {
    await db.transaction(() async {
      if (!enabled) await clearFuture(rule.id);
      await (db.update(db.activitySchedule)..where((r) => r.id.equals(rule.id)))
          .write(ActivityScheduleCompanion(enabled: Value(enabled)));
      await refresh();
    });
  }

  Future<void> clearFuture(int scheduleId) async {
    await (db.delete(db.activityScheduleException)..where(
          (r) =>
              r.scheduleId.equals(scheduleId) &
              r.startedAt.isBiggerThanValue(clock.now().millisecondsSinceEpoch),
        ))
        .go();
    final rows =
        await (db.select(db.activityOccurrence)..where(
              (r) =>
                  r.scheduleId.equals(scheduleId) &
                  r.startedAt.isBiggerThanValue(
                    clock.now().millisecondsSinceEpoch,
                  ),
            ))
            .get();
    for (final row in rows) {
      if (row.status == 'deleted') continue;
      await cancelLog(row);
      await (db.delete(
        db.activityOccurrence,
      )..where((r) => r.id.equals(row.id))).go();
    }
  }

  Future<void> cancelLog(ActivityOccurrenceData row) async {
    if (row.activityLogId != null &&
        row.startedAt > clock.now().millisecondsSinceEpoch) {
      await (db.delete(
            db.activityLog,
          )..where((r) => r.id.equals(row.activityLogId!) & r.endedAt.isNull()))
          .go();
    }
  }

  Future<void> refresh() async {
    final now = clock.now();
    final rules = await (db.select(
      db.activitySchedule,
    )..where((r) => r.enabled.equals(true))).get();
    final existing = await db.select(db.activityOccurrence).get();
    final excluded = await db.select(db.activityScheduleException).get();
    final keys = {
      for (final row in existing) '${row.scheduleId}:${row.startedAt}',
      for (final row in excluded) '${row.scheduleId}:${row.startedAt}',
    };
    for (final rule in rules) {
      final weekdays = rule.weekdays.split(',').map(int.parse).toSet();
      for (var offset = 0; offset <= 8; offset++) {
        final day = DateTime(now.year, now.month, now.day + offset);
        final start = activityScheduleStart(day, rule.startMinute);
        if (!weekdays.contains(day.weekday) ||
            start.millisecondsSinceEpoch < rule.validFrom ||
            (rule.validUntil != null &&
                day.millisecondsSinceEpoch > rule.validUntil!)) {
          continue;
        }
        if (!keys.add('${rule.id}:${start.millisecondsSinceEpoch}')) {
          continue;
        }
        await db
            .into(db.activityOccurrence)
            .insert(
              ActivityOccurrenceCompanion.insert(
                scheduleId: Value(rule.id),
                activityId: rule.activityId,
                startedAt: start.millisecondsSinceEpoch,
                durationMinutes: Value(rule.durationMinutes),
                actionAt: activityScheduleActionAt(
                  start,
                  rule.confirmationMode,
                  rule.previousDayMinute,
                ).millisecondsSinceEpoch,
                confirmationMode: rule.confirmationMode,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
    }
    for (final row in existing.where((row) => row.status == 'planned')) {
      final log = row.activityLogId == null
          ? null
          : await db.activityDao.getActivityLogByIdOrNull(row.activityLogId!);
      final status = log == null
          ? 'skipped'
          : log.endedAt != null
          ? 'recorded'
          : null;
      if (status != null) {
        await (db.update(db.activityOccurrence)
              ..where((r) => r.id.equals(row.id) & r.status.equals('planned')))
            .write(ActivityOccurrenceCompanion(status: Value(status)));
      }
    }
    final expired =
        await (db.select(db.activityOccurrence)..where(
              (row) =>
                  row.status.equals('pending') &
                  row.startedAt.isSmallerOrEqualValue(
                    now.millisecondsSinceEpoch,
                  ),
            ))
            .get();
    final expiredIds = expired.map((row) => row.id).toList();
    if (expiredIds.isNotEmpty) {
      await (db.update(db.activityOccurrence)
            ..where((r) => r.id.isIn(expiredIds) & r.status.equals('pending')))
          .write(const ActivityOccurrenceCompanion(status: Value('missed')));
    }
  }

  /// A transaction makes UI taps and notification responses idempotent.
  Future<bool> matchesOccurrenceVersion(
    ActivityOccurrenceData row,
    int? expectedStartedAt,
    int? expectedRevision,
  ) async {
    final revision =
        (await (db.select(
              db.activityOccurrenceReschedule,
            )..where((r) => r.occurrenceId.equals(row.id))).getSingleOrNull())
            ?.notificationRevision ??
        0;
    if (expectedRevision == null) {
      return revision == 0 &&
          (expectedStartedAt == null || expectedStartedAt == row.startedAt);
    }
    return expectedStartedAt == row.startedAt && expectedRevision == revision;
  }

  Future<int?> confirm(
    int occurrenceId, {
    bool fromNotification = false,
    int? expectedStartedAt,
    int? expectedRevision,
  }) => db.transaction(() async {
    final row = await (db.select(
      db.activityOccurrence,
    )..where((r) => r.id.equals(occurrenceId))).getSingleOrNull();
    if (row == null ||
        row.status != 'pending' ||
        row.startedAt <= clock.now().millisecondsSinceEpoch) {
      return null;
    }
    if ((fromNotification ||
            expectedStartedAt != null ||
            expectedRevision != null) &&
        !await matchesOccurrenceVersion(
          row,
          expectedStartedAt,
          expectedRevision,
        )) {
      return null;
    }
    final log = await db.activityDao.insertActivityLog(
      ActivityLogCompanion.insert(
        activityId: row.activityId,
        startedAt: row.startedAt,
      ),
    );
    await (db.update(
      db.activityOccurrence,
    )..where((r) => r.id.equals(row.id))).write(
      ActivityOccurrenceCompanion(
        status: const Value('planned'),
        activityLogId: Value(log.id),
      ),
    );
    return log.id;
  });

  Future<void> skip(
    int id, {
    bool fromNotification = false,
    int? expectedStartedAt,
    int? expectedRevision,
  }) async {
    await _skip(
      id,
      fromNotification: fromNotification,
      expectedStartedAt: expectedStartedAt,
      expectedRevision: expectedRevision,
    );
  }

  Future<bool> _skip(
    int id, {
    bool fromNotification = false,
    int? expectedStartedAt,
    int? expectedRevision,
  }) => db
      .transaction(() async {
        final row = await (db.select(
          db.activityOccurrence,
        )..where((r) => r.id.equals(id))).getSingleOrNull();
        if (row == null ||
            row.status == 'deleted' ||
            row.startedAt <= clock.now().millisecondsSinceEpoch) {
          return false;
        }
        if ((fromNotification ||
                expectedStartedAt != null ||
                expectedRevision != null) &&
            !await matchesOccurrenceVersion(
              row,
              expectedStartedAt,
              expectedRevision,
            )) {
          return false;
        }
        await cancelLog(row);
        await (db.update(db.activityOccurrence)..where((r) => r.id.equals(id)))
            .write(const ActivityOccurrenceCompanion(status: Value('skipped')));
        return true;
      })
      .then((changed) async {
        if (changed) await cancelConfirmation?.call(id);
        return changed;
      });

  /// Keep the occurrence key as a tombstone so recurring refresh cannot recreate it.
  /// Executed sessions are managed through activity history, never deleted here.
  Future<void> removeOccurrence(
    int id, {
    int? expectedStartedAt,
    int? expectedRevision,
  }) => db
      .transaction(() async {
        final row = await (db.select(
          db.activityOccurrence,
        )..where((r) => r.id.equals(id))).getSingleOrNull();
        if (row == null || row.status == 'deleted') return;
        if ((expectedStartedAt != null || expectedRevision != null) &&
            !await matchesOccurrenceVersion(
              row,
              expectedStartedAt,
              expectedRevision,
            )) {
          throw StateError('Activity changed; reopen the session');
        }
        final log = row.activityLogId == null
            ? null
            : await db.activityDao.getActivityLogByIdOrNull(row.activityLogId!);
        if (row.status == 'recorded' ||
            (log != null &&
                log.startedAt <= clock.now().millisecondsSinceEpoch)) {
          throw StateError('An executed activity must be managed in history');
        }
        await cancelLog(row);
        await (db.update(
          db.activityOccurrence,
        )..where((r) => r.id.equals(id))).write(
          const ActivityOccurrenceCompanion(
            status: Value('deleted'),
            activityLogId: Value(null),
          ),
        );
      })
      .then((_) async {
        await cancelConfirmation?.call(id);
      });

  Future<void> removeSchedule(int id) => db.transaction(() async {
    final sessions =
        await (db.select(db.activityOccurrence).join([
                innerJoin(
                  db.activityLog,
                  db.activityLog.id.equalsExp(
                    db.activityOccurrence.activityLogId,
                  ),
                ),
              ])
              ..where(db.activityOccurrence.scheduleId.equals(id))
              ..where(
                db.activityLog.startedAt.isSmallerOrEqualValue(
                      clock.now().millisecondsSinceEpoch,
                    ) |
                    db.activityLog.endedAt.isNotNull(),
              ))
            .get();
    final retainedIds = sessions
        .map((row) => row.readTable(db.activityOccurrence).id)
        .toList();
    if (retainedIds.isNotEmpty) {
      // Session duration is historical data even after its recurrence is removed.
      await (db.update(db.activityOccurrence)
            ..where((row) => row.id.isIn(retainedIds)))
          .write(const ActivityOccurrenceCompanion(scheduleId: Value(null)));
    }
    await clearFuture(id);
    await (db.delete(db.activitySchedule)..where((r) => r.id.equals(id))).go();
  });

  Future<ActivityOccurrenceData> planOnce({
    required int activityId,
    required DateTime start,
    required int? durationMinutes,
    bool allowInProgress = false,
  }) => db.transaction(() async {
    if (durationMinutes != null && durationMinutes <= 0) {
      throw ArgumentError('Invalid planned activity duration');
    }
    final now = clock.now();
    final hasStarted = !start.isAfter(now);
    if (hasStarted) {
      final activity = await db.activityDao.getActivityById(activityId);
      final effectiveDuration = durationMinutes ?? activity.durationMinutes;
      if (!allowInProgress ||
          (effectiveDuration != null &&
              !start.add(Duration(minutes: effectiveDuration)).isAfter(now))) {
        throw ArgumentError('The planned activity cannot be started');
      }
    }
    final log = hasStarted
        ? await insertActivitySession(db, activityId: activityId, start: start)
        : await db.activityDao.insertActivityLog(
            ActivityLogCompanion.insert(
              activityId: activityId,
              startedAt: start.millisecondsSinceEpoch,
            ),
          );
    return db
        .into(db.activityOccurrence)
        .insertReturning(
          ActivityOccurrenceCompanion.insert(
            activityId: activityId,
            startedAt: start.millisecondsSinceEpoch,
            durationMinutes: Value(durationMinutes),
            confirmationMode: 'automatic',
            actionAt: start
                .subtract(activityPreparationLeadTime)
                .millisecondsSinceEpoch,
            status: const Value('planned'),
            activityLogId: Value(log.id),
          ),
        );
  });

  Future<void> move(
    int id,
    DateTime start, {
    int? expectedStartedAt,
    int? expectedRevision,
  }) => db.transaction(() async {
    final row = await (db.select(
      db.activityOccurrence,
    )..where((r) => r.id.equals(id))).getSingle();
    if (!['pending', 'planned'].contains(row.status) ||
        start.isBefore(clock.now()) ||
        row.startedAt <= clock.now().millisecondsSinceEpoch) {
      throw ArgumentError('Only future occurrences can be moved');
    }
    if ((expectedStartedAt != null || expectedRevision != null) &&
        !await matchesOccurrenceVersion(
          row,
          expectedStartedAt,
          expectedRevision,
        )) {
      throw StateError('Activity changed; reopen the session');
    }
    if (start.millisecondsSinceEpoch == row.startedAt) return;
    final rule = row.scheduleId == null
        ? null
        : await (db.select(
            db.activitySchedule,
          )..where((r) => r.id.equals(row.scheduleId!))).getSingleOrNull();
    final alreadyPlanned = row.status == 'planned';
    if (alreadyPlanned) {
      final log = row.activityLogId == null
          ? null
          : await db.activityDao.getActivityLogByIdOrNull(row.activityLogId!);
      if (log == null ||
          log.endedAt != null ||
          log.startedAt <= clock.now().millisecondsSinceEpoch ||
          log.startedAt != row.startedAt) {
        throw StateError('Only an unstarted reservation can be moved');
      }
    }
    await db.customStatement(
      'INSERT INTO activity_occurrence_reschedule(occurrence_id,original_started_at,notification_revision) VALUES(?,?,1) ON CONFLICT(occurrence_id) DO UPDATE SET notification_revision=notification_revision+1',
      [row.id, row.startedAt],
    );
    if (row.scheduleId != null) {
      await db
          .into(db.activityScheduleException)
          .insert(
            ActivityScheduleExceptionCompanion.insert(
              scheduleId: row.scheduleId!,
              startedAt: row.startedAt,
              occurrenceId: Value(row.id),
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
    // The occurrence is the stable session. Re-arm its unstarted execution
    // reservation so monitor and owned-target cleanup observe the old log end.
    await cancelLog(row);
    await (db.update(
      db.activityOccurrence,
    )..where((r) => r.id.equals(id))).write(
      ActivityOccurrenceCompanion(
        startedAt: Value(start.millisecondsSinceEpoch),
        status: const Value('pending'),
        askedAt: const Value(null),
        targetRequestedAt: const Value(null),
        activityLogId: const Value(null),
        actionAt: Value(
          activityScheduleActionAt(
            start,
            row.confirmationMode,
            rule?.previousDayMinute ?? 19 * 60,
          ).millisecondsSinceEpoch,
        ),
      ),
    );
    if (alreadyPlanned) await confirm(id);
    // Keep cancellation inside the same lock as notification decisions so
    // it cannot remove a newer prompt already delivered for this stable ID.
    await cancelConfirmation?.call(id);
  });
}
