import 'dart:async';

import 'package:clock/clock.dart';
import 'package:diabeatthis/common/family_sync/typed_caregiver_operation_receiver.dart';
import 'package:diabeatthis/common/monitoring/activity_monitoring_phase.dart';
import 'package:diabeatthis/core/domain/model/temporary_target.dart' as domain;
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/logger/logger.dart';
import 'package:diabeatthis/core/notifications/domain/events/temp_target_notification.dart';
import 'package:diabeatthis/core/notifications/domain/models/hash_notification_id_factory.dart';
import 'package:diabeatthis/core/notifications/domain/models/notification_event_type.dart';
import 'package:diabeatthis/core/notifications/domain/models/notification_key.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/foreground/collector/next_activity_collector.dart';
import 'package:diabeatthis/foreground/event/internal/activity_event.dart';
import 'package:diabeatthis/foreground/event/internal/monitoring_status_changed.dart';
import 'package:diabeatthis/foreground/event/internal/treatment_available_event.dart';
import 'package:diabeatthis/foreground/runtime/task_cancelled_exception.dart';
import 'package:diabeatthis/foreground/task/base/collector_context.dart';
import 'package:diabeatthis/foreground/task/tasks/activity_monitor_task/activity_monitor_task.dart';
import 'package:diabeatthis/foreground/task/tasks/activity_monitor_task/executors/idle_executor.dart';
import 'package:diabeatthis/foreground/task/tasks/activity_monitor_task/executors/monitor_active_activity_executor.dart';
import 'package:diabeatthis/foreground/task/tasks/activity_monitor_task/executors/monitor_until_activity_executor.dart';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_caregiver_operation_inbox.dart';
import '../utils/fake_notifications_controller.dart';
import '../utils/fake_runtime_harness.dart';

void main() {
  LogRuntimeConfig.configure(isUnitTest: true, enableBuffer: false);

  group('ActivityMonitorTask', () {
    test(
      'an activity received from a caregiver starts at its scheduled time',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);
        await db.customStatement(
          "UPDATE family_sync_identity SET owner_uid='child', source_id='source', "
          'enabled=1, enabled_revision=1 WHERE singleton=1',
        );
        var now = DateTime.fromMillisecondsSinceEpoch(
          DateTime.now().millisecondsSinceEpoch,
        );
        final start = now.add(const Duration(minutes: 30));
        await withClock(Clock(() => now), () async {
          final harness = _startHarness(db, FakeNotificationsController());
          addTearDown(harness.dispose);
          final collector = NextActivityCollector();
          addTearDown(collector.dispose);
          final task = ActivityMonitorTask();
          _runTask(task, harness);
          collector.start(
            CollectorContext.fromRuntimeContext(harness.runtimeContext),
          );
          await _settle();

          const draft = 'draft_12345678901234567890';
          final inbox = TestCaregiverOperationInbox()
            ..add(
              CaregiverDomainOperation(
                operationId: draft,
                authorUid: 'caregiver',
                consentRevision: 1,
                kind: 'activityOccurrences',
                payload: {
                  'activityId': null,
                  'activity': {
                    'name': 'Spacer',
                    'percentagePre': 90,
                    'percentagePost': 95,
                    'durationMinutes': 30,
                  },
                  'startedAt': start.millisecondsSinceEpoch,
                  'durationMinutes': 30,
                },
                id: null,
              ),
            );
          final receiver = TypedCaregiverOperationReceiver(
            inbox: inbox,
            db: db,
          );
          final applied = await receiver.receivePending(
            const TypedFamilyMirrorScope(
              ownerUid: 'child',
              sourceId: 'source',
              consentRevision: 1,
            ),
            permitted: () async => true,
          );
          expect(applied, 1);
          final occurrence = await db.select(db.activityOccurrence).getSingle();
          expect(inbox.bound[draft], occurrence.id);
          final activityLogId = occurrence.activityLogId!;
          await _settle();

          final detected = harness.emittedEvents
              .whereType<NextActivityEvent>()
              .single;
          expect(detected.activityLogId, activityLogId);
          expect(detected.startsAt, start);
          expect(
            harness.emittedEvents.whereType<ActivityStartedEvent>(),
            isEmpty,
          );
          harness.dispatchEventToTask(task, detected);
          await _settle();

          now = start.subtract(const Duration(seconds: 1));
          await _dispatchTick(harness, now);
          expect(task.state, isA<MonitorUntilActivityExecutor>());

          now = start;
          await _dispatchTick(harness, now);
          expect(task.state, isA<MonitorActiveActivityExecutor>());
          expect(
            harness.emittedEvents
                .whereType<ActivityMonitoringStatusChanged>()
                .map((event) => event.status.phase),
            contains(ActivityMonitoringPhase.active),
          );

          now = start.add(const Duration(minutes: 30));
          await _dispatchTick(harness, now);
          final log = await db.activityDao.getActivityLogById(activityLogId);
          expect(log.endedAt, now.millisecondsSinceEpoch);
        });
      },
    );

    test(
      'waits for planned activity and automatically finishes at planned end',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);

        var now = DateTime(2026, 3, 23, 12);
        final startsAt = now.add(const Duration(minutes: 10));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 30);

        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);

          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();

          expect(task.state, isA<MonitorUntilActivityExecutor>());
          expect(notifications.shownEvents, hasLength(1));
          expect(
            notifications.shownEvents.single,
            isA<TempTargetNotificationEvent>(),
          );

          harness.dispatchEvent(
            TreatmentAvailableEvent<domain.TemporaryTarget>(
              _temporaryTarget(now),
            ),
          );
          await _settle();

          now = startsAt.subtract(const Duration(minutes: 1));
          await _dispatchTick(harness, now);

          expect(task.state, isA<MonitorUntilActivityExecutor>());
          expect(notifications.shownEvents, hasLength(1));

          now = startsAt;
          await _dispatchTick(harness, now);

          expect(task.state, isA<MonitorActiveActivityExecutor>());
          expect(notifications.shownEvents, hasLength(1));

          now = startsAt.add(const Duration(minutes: 29));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, hasLength(1));

          now = startsAt.add(const Duration(minutes: 30));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, hasLength(1));
          final log = await db.activityDao.getActivityLogById(1);
          expect(log.endedAt, now.millisecondsSinceEpoch);
          expect(task.state, isA<ActivityMonitorStateIdle>());
          expect(
            harness.emittedEvents
                .whereType<ActivityMonitoringStatusChanged>()
                .map((event) => event.status.phase),
            [
              ActivityMonitoringPhase.planned,
              ActivityMonitoringPhase.preparing,
              ActivityMonitoringPhase.active,
              ActivityMonitoringPhase.idle,
            ],
          );
        });
      },
    );

    test(
      'shows activity temp target reminder 45 minutes before activity',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);

        var now = DateTime(2026, 3, 23, 12);
        final startsAt = now.add(const Duration(minutes: 60));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 30);

        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);

          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();

          expect(task.state, isA<MonitorUntilActivityExecutor>());
          expect(notifications.shownEvents, isEmpty);

          now = startsAt.subtract(const Duration(minutes: 46));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, isEmpty);

          now = startsAt.subtract(const Duration(minutes: 45));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, hasLength(1));
          final event = notifications.shownEvents.single;
          expect(event, isA<TempTargetNotificationEvent>());
          expect((event as TempTargetNotificationEvent).entityId, 1);
          expect(event.targetType, 'activity');
          expect(task.state, isA<MonitorUntilActivityExecutor>());
        });
      },
    );

    test(
      'repeats activity temp target reminder every 5 minutes until target event',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);

        var now = DateTime(2026, 3, 23, 12);
        final startsAt = now.add(const Duration(minutes: 45));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 30);

        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);

          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();

          expect(notifications.shownEvents, hasLength(1));

          now = now.add(const Duration(minutes: 5));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, hasLength(2));

          harness.dispatchEvent(
            TreatmentAvailableEvent<domain.TemporaryTarget>(
              _temporaryTarget(now),
            ),
          );
          await _settle();

          now = now.add(const Duration(minutes: 5));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, hasLength(2));
          expect(task.state, isA<MonitorUntilActivityExecutor>());

          now = startsAt;
          await _dispatchTick(harness, now);

          expect(task.state, isA<MonitorActiveActivityExecutor>());
        });
      },
    );

    test(
      'delayed wakeup finishes at planned end and returns to idle',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);

        var now = DateTime(2026, 3, 23, 12);
        final startsAt = now.subtract(const Duration(minutes: 10));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 15);

        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);

          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();

          expect(task.state, isA<MonitorActiveActivityExecutor>());

          now = startsAt.add(const Duration(hours: 4));
          await _dispatchTick(harness, now);

          expect(notifications.shownEvents, isEmpty);
          final log = await db.activityDao.getActivityLogById(1);
          expect(
            log.endedAt,
            startsAt.add(const Duration(minutes: 15)).millisecondsSinceEpoch,
          );
          expect(notifications.cancelAllCalled, isFalse);
          expect(
            notifications.cancelledIds,
            unorderedEquals([
              const HashNotificationIdFactory().create(
                TempTargetNotificationEvent.activity(entityId: 1).key,
              ),
              const HashNotificationIdFactory().create(
                const NotificationKey(
                  type: NotificationEventType.activityFinished,
                  entityId: 1,
                ),
              ),
            ]),
          );
          expect(task.state, isA<ActivityMonitorStateIdle>());
        });
      },
    );

    test(
      'activity without duration remains active until manual stop event',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);

        var now = DateTime(2026, 3, 23, 12);
        final startsAt = now.subtract(const Duration(minutes: 5));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: null);

        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);

          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();

          await _dispatchTick(harness, now);
          expect(notifications.shownEvents, isEmpty);

          var log = await db.activityDao.getActivityLogById(1);
          expect(log.endedAt, isNull);

          now = now.add(const Duration(minutes: 2));
          await db.activityDao.updateActivityLog(
            ActivityLogCompanion(
              id: const Value(1),
              activityId: const Value(1),
              startedAt: Value(startsAt.millisecondsSinceEpoch),
              endedAt: Value(now.millisecondsSinceEpoch),
            ),
          );
          harness.dispatchEventToTask(
            task,
            ActivityStoppedEvent(
              activityLogId: 1,
              activityId: 1,
              startsAt: startsAt,
              stoppedAt: now,
            ),
          );
          await _settle();

          log = await db.activityDao.getActivityLogById(1);
          expect(log.endedAt, now.millisecondsSinceEpoch);
          expect(task.state, isA<ActivityMonitorStateIdle>());
        });
      },
    );

    test(
      'restart after the deadline closes the activity without waiting for a tick',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);
        final startsAt = DateTime(2026, 10, 28, 17);
        final now = startsAt.add(const Duration(hours: 4));
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 60);
        await withClock(Clock.fixed(now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);
          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();
          final log = await db.activityDao.getActivityLogById(1);
          expect(
            log.endedAt,
            startsAt.add(const Duration(hours: 1)).millisecondsSinceEpoch,
          );
          expect(task.state, isA<ActivityMonitorStateIdle>());
          expect(notifications.shownEvents, isEmpty);
        });
      },
    );

    test(
      'manual stop interrupts a timed activity without later changing its end',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        addTearDown(db.close);
        var now = DateTime(2026, 10, 28, 17);
        final startsAt = now;
        await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 60);
        await withClock(Clock(() => now), () async {
          final notifications = FakeNotificationsController();
          final harness = _startHarness(db, notifications);
          addTearDown(harness.dispose);
          final task = ActivityMonitorTask();
          _runTask(task, harness);
          await _settle();
          now = startsAt.add(const Duration(minutes: 35));
          final stoppedAt = now;
          await db.activityDao.updateActivityLog(
            ActivityLogCompanion(
              id: const Value(1),
              activityId: const Value(1),
              startedAt: Value(startsAt.millisecondsSinceEpoch),
              endedAt: Value(stoppedAt.millisecondsSinceEpoch),
            ),
          );
          harness.dispatchEventToTask(
            task,
            ActivityStoppedEvent(
              activityLogId: 1,
              activityId: 1,
              startsAt: startsAt,
              stoppedAt: stoppedAt,
            ),
          );
          await _settle();
          now = startsAt.add(const Duration(hours: 2));
          await _dispatchTick(harness, now);
          expect(
            (await db.activityDao.getActivityLogById(1)).endedAt,
            stoppedAt.millisecondsSinceEpoch,
          );
          expect(task.state, isA<ActivityMonitorStateIdle>());
          expect(notifications.shownEvents, isEmpty);
        });
      },
    );

    test('cancelled planned activity returns to idle', () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);

      final now = DateTime(2026, 3, 23, 12);
      final startsAt = now.add(const Duration(minutes: 60));
      await _seedActivityLog(db, startsAt: startsAt, durationMinutes: 30);

      await withClock(Clock(() => now), () async {
        final notifications = FakeNotificationsController();
        final harness = _startHarness(db, notifications);
        addTearDown(harness.dispose);

        final task = ActivityMonitorTask();
        _runTask(task, harness);
        await _settle();

        expect(task.state, isA<MonitorUntilActivityExecutor>());

        await db.activityDao.removeActivityLog(
          ActivityLogCompanion(id: const Value(1)),
        );
        harness.dispatchEventToTask(
          task,
          ActivityCancelledEvent(
            activityLogId: 1,
            activityId: 1,
            startsAt: startsAt,
          ),
        );
        await _settle();

        expect(notifications.shownEvents, isEmpty);
        expect(task.state, isA<ActivityMonitorStateIdle>());
      });
    });
  });
}

void _runTask(ActivityMonitorTask task, FakeRuntimeHarness harness) {
  unawaited(
    task.run(harness.runtimeContext).catchError((Object error) {
      if (error is! TaskCancelledException) {
        throw error;
      }
    }),
  );
}

FakeRuntimeHarness _startHarness(
  DatabaseImpl db,
  FakeNotificationsController notifications,
) {
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      notificationsControllerForegroundProvider.overrideWithValue(
        notifications,
      ),
    ],
  );

  return FakeRuntimeHarness(container: container);
}

Future<void> _seedActivityLog(
  DatabaseImpl db, {
  required DateTime startsAt,
  required int? durationMinutes,
}) async {
  await db.customInsert(
    '''
    INSERT INTO activity (
      id,
      name,
      percentage_pre,
      percentage_post,
      duration_minutes
    ) VALUES (1, 'Spacer', 10, 20, ?)
    ''',
    variables: [Variable<int>(durationMinutes)],
  );

  await db.customInsert(
    '''
    INSERT INTO activity_log (
      id,
      activity_id,
      started_at
    ) VALUES (1, 1, ?)
    ''',
    variables: [Variable<int>(startsAt.millisecondsSinceEpoch)],
  );
}

domain.TemporaryTarget _temporaryTarget(DateTime createdAt) {
  return domain.TemporaryTarget(
    nightscoutId: 'target-1',
    createdAt: createdAt,
    durationInMiliseconds: const Duration(hours: 1).inMilliseconds,
    duration: 60,
    targetBottom: 150,
    targetTop: 150,
  );
}

Future<void> _dispatchTick(FakeRuntimeHarness harness, DateTime now) async {
  harness.dispatchTick(now);
  await _settle();
}

Future<void> _settle({int times = 10}) async {
  for (var i = 0; i < times; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
