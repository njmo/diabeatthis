import 'package:clock/clock.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller_provider.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_progress.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/mappers/meal_drift_mapper.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/domain/events/meal_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/domain/models/hash_notification_id_factory.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/features/meal_advisor/data/providers/extended_carbs_schedule_settings_provider.dart';
import 'package:diabeatthis/features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/complete_meal_use_case.dart';
import 'package:diabeatthis/features/meal_summary/domain/use_cases/record_meal_add_on_use_case.dart';
import 'package:diabeatthis/features/meal_summary/domain/utils/meal_completion_amounts.dart';
import 'package:diabeatthis/foreground/providers/latest_bolus_wizard_provider.dart';
import 'package:diabeatthis/foreground/runtime/task_cancelled_exception.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/executors/finalize_meal_executor.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/executors/new_meal_check_executor.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/executors/wait_for_bolus_executor.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/helpers/meal_add_on_bolus_waiter.dart';
import 'package:diabeatthis/foreground/task/tasks/meal_monitor_task/meal_monitor_context.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../features/meal_summary/domain/use_cases/record_meal_add_on_use_case_test.dart'
    show addOnDraft, seedAddOnMeal;
import '../../helpers/delivered_meal_bolus.dart';
import '../utils/fake_notifications_controller.dart';
import '../utils/fake_runtime_harness.dart';
import 'meal_monitor_test.dart' show testBolusWizard;

void main() {
  final start = DateTime(2026, 11, 2, 12);
  final requestAt = start.add(const Duration(minutes: 10));
  late DatabaseImpl db;
  late ProviderContainer container;
  late FakeNotificationsController notifications;
  late FakeRuntimeHarness harness;

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    notifications = FakeNotificationsController();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        notificationsControllerUiProvider.overrideWithValue(notifications),
        notificationsControllerForegroundProvider.overrideWithValue(
          notifications,
        ),
        extendedCarbsScheduleSettingsProvider.overrideWith(
          (ref) async => const ExtendedCarbsScheduleSettings.defaults(),
        ),
      ],
    );
    harness = FakeRuntimeHarness(container: container);
    await seedAddOnMeal(db, start);
  });
  tearDown(() async {
    harness.cancel();
    container.dispose();
    await db.close();
  });

  Future<MealMonitorContext> monitorContext() async => MealMonitorContext(
    activeMeal: (await db.mealDao.getMealById(1))!.toDomain(),
  );

  Future<void> add() async {
    final draft = await addOnDraft(db, meat: 200);
    await withClock(
      Clock.fixed(requestAt),
      () => container.read(recordMealAddOnUseCaseProvider).call(draft),
    );
  }

  test(
    'cold monitor recovers a persisted calculator response and does not ask the initial bolus twice',
    () async {
      await add();
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('cold-response','aaps',?,44)",
        [requestAt.add(const Duration(minutes: 1)).millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(
        db,
        requestAt.add(const Duration(minutes: 1)),
      );
      container
          .read(latestBolusWizardProvider.notifier)
          .update(
            testBolusWizard(
              createdAt: requestAt.add(const Duration(minutes: 2)),
              carbs: 0,
            ),
          );
      final completed = await withClock(
        Clock.fixed(requestAt.add(const Duration(minutes: 2))),
        () async => const MealAddOnBolusWaiter()(
          harness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        ),
      );
      expect(completed, isTrue);
      expect((await readMealAddOnBolusContext(db, 1))!.coveredCarbs, 44);
      expect(
        (await db.mealWizardLinkDao.forMeal(1)).single.relationType,
        'initial',
      );
      expect(
        notifications.shownEvents.whereType<MealSuggestionNotificationEvent>(),
        isEmpty,
      );
      expect(notifications.shownEvents, isEmpty);
      expect((await db.mealDao.getMealById(1))!.status, 'eating-extra');
    },
  );

  test(
    'expired eat-first add-on reminds about unpaid carbs and defers eCarbs until finishing',
    () async {
      await add();
      await withClock(
        Clock.fixed(requestAt.add(const Duration(minutes: 11))),
        () async {
          final pending = const MealAddOnBolusWaiter()(
            harness.runtimeContext,
            await monitorContext(),
            remindImmediately: false,
          );
          await pumpEventQueue(times: 100);
          final event =
              notifications.shownEvents.single
                  as MealSuggestionNotificationEvent;
          expect(event.carbs, 44);
          expect(event.extendedCarbs, 0);
          expect(event.extendedCarbsAreAdditional, isTrue);
          expect(event.body, isNot(contains('eCarbs')));
          final cancelled = expectLater(
            pending,
            throwsA(isA<TaskCancelledException>()),
          );
          harness.cancel();
          await cancelled;
        },
      );
    },
  );

  test(
    'confirmed add-on context resumes eating after restart without waiting for another calculator',
    () async {
      await add();
      await acceptDeliveredMealAddOnBolus(
        db,
        1,
        testBolusWizard(
          createdAt: requestAt.add(const Duration(seconds: 20)),
          carbs: 44,
        ),
        requestedAt: requestAt,
      );
      expect(
        await const MealAddOnBolusWaiter()(
          harness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        ),
        isTrue,
      );
      expect(harness.activeWaitersCount, 0);
      expect(notifications.shownEvents, isEmpty);
    },
  );

  test(
    'a partial actual calculator replaces the obsolete AAPS instruction with remaining carbs',
    () async {
      await add();
      const initialInstruction = AapsBolusSuggestionNotificationEvent(
        mealId: 1,
        carbs: 44,
      );
      await notifications.show(initialInstruction);
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('partial','aaps',?,20)",
        [requestAt.add(const Duration(minutes: 1)).millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(
        db,
        requestAt.add(const Duration(minutes: 1)),
      );
      await withClock(
        Clock.fixed(requestAt.add(const Duration(minutes: 11))),
        () async {
          final pending = const MealAddOnBolusWaiter()(
            harness.runtimeContext,
            await monitorContext(),
            remindImmediately: false,
          );
          await pumpEventQueue(times: 100);
          expect(
            notifications.cancelledIds,
            contains(
              const HashNotificationIdFactory().create(initialInstruction.key),
            ),
          );
          final updated = notifications.shownEvents
              .whereType<AapsBolusSuggestionNotificationEvent>()
              .last;
          expect(updated.carbs, 24);
          expect(updated.extendedCarbs, 0);
          expect(updated.extendedCarbsAreAdditional, isTrue);
          expect(
            (notifications.shownEvents
                    .whereType<MealSuggestionNotificationEvent>())
                .single
                .carbs,
            24,
          );
          final cancelled = expectLater(
            pending,
            throwsA(isA<TaskCancelledException>()),
          );
          harness.cancel();
          await cancelled;
        },
      );
    },
  );

  test(
    'post-meal completion waits for the sum of separate bolus and eCarbs records',
    () async {
      await db.mealDao.updateMealStatus(1, 'planned');
      await db.mealDao.updateMealStatus(1, 'waited-eating', occurredAt: start);
      await add();
      final end = requestAt.add(const Duration(minutes: 2));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final pending = (await readMealAddOnBolusContext(db, 1))!;
      expect(pending.requestedCarbs, 2);
      await (db.update(db.meal)..where((row) => row.id.equals(1))).write(
        MealCompanion(
          addOnBolusContext: drift.Value(
            pending
                .copyWith(
                  requestedExtendedCarbs: 10,
                  extendedCarbsConfirmed: false,
                )
                .encode(),
          ),
        ),
      );
      for (final second in [10, 25]) {
        final at = end.add(Duration(seconds: second));
        await db.customStatement(
          'INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES (?,\'aaps\',?,1)',
          ['pending-response-$second', at.millisecondsSinceEpoch],
        );
        await seedDeliveredMealBolus(db, at);
      }
      final context = await monitorContext();
      var now = end.add(const Duration(seconds: 30));
      final next = await withClock(Clock(() => now), () async {
        final calculator = container.read(
          mealCalculatorRequestControllerProvider,
        );
        await calculator.register(
          const AapsBolusSuggestionNotificationEvent(
            mealId: 1,
            carbs: 0,
            extendedCarbs: 10,
            extendedCarbsDelayMinutes: 45,
            extendedCarbsDurationMinutes: 120,
          ),
        );
        final running = WaitForBolusExecutor().execute(
          harness.runtimeContext,
          context,
        );
        await pumpEventQueue(times: 150);
        final coverage = (await readMealAddOnBolusContext(db, 1))!;
        expect(coverage.awaitingBolus, isFalse);
        expect(coverage.extendedCarbsConfirmed, isFalse);
        expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');

        final scheduled = end.add(const Duration(minutes: 45, seconds: 25));
        for (final index in [0, 0, 1]) {
          await calculator.observe({
            'submissions': [],
            'extendedCarb': {
              'id': 'extended-part-$index',
              'carbs': 6,
              'valid': true,
              'at': scheduled
                  .add(Duration(seconds: index))
                  .millisecondsSinceEpoch,
              'duration': const Duration(hours: 2).inMilliseconds,
            },
          });
          now = now.add(const Duration(seconds: 6));
          harness.dispatchTick(now);
          await pumpEventQueue(times: 100);
          if (index == 0) {
            expect(
              (await db.mealDao.getMealById(1))!.status,
              'waiting-for-bolus',
            );
          }
        }
        return running.timeout(const Duration(seconds: 3));
      });
      expect(next, isA<FinalizeMealExecutor>());
      expect((await db.mealDao.getMealById(1))!.status, 'eaten-bolused');
      expect((await db.mealDao.getMealById(1))!.treatmentSurplus, isTrue);
      await next.execute(harness.runtimeContext, context);
      expect((await db.mealDao.getMealById(1))!.status, 'summarized');
      expect(notifications.scheduledEvents, isEmpty);
      expect(
        (await db.mealWizardLinkDao.forMeal(
          1,
        )).map((link) => link.relationType),
        ['continuation', 'continuation'],
      );
    },
  );

  test(
    'food-first completion with covered carbs waits for eCarbs and then summarizes',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      final result = await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final requested = result.aapsCarbs!.extendedCarbs;
      expect(result.requiresBolus, isTrue);
      expect(result.aapsCarbs!.carbs, 0);
      expect(requested, greaterThan(0));

      final context = await monitorContext();
      final openedAt = end.add(const Duration(seconds: 5));
      var now = openedAt;
      final next = await withClock(Clock(() => now), () async {
        final calculator = container.read(
          mealCalculatorRequestControllerProvider,
        );
        await calculator.register(
          AapsBolusSuggestionNotificationEvent(
            mealId: 1,
            carbs: 0,
            extendedCarbs: requested,
            extendedCarbsDelayMinutes: 45,
            extendedCarbsDurationMinutes: 120,
          ),
        );
        final running = WaitForBolusExecutor().execute(
          harness.runtimeContext,
          context,
        );
        await pumpEventQueue(times: 150);
        // A zero-carb calculator event does not confirm the eCarbs.
        expect(
          (await readMealAddOnBolusContext(db, 1))!.extendedCarbsConfirmed,
          isFalse,
        );
        expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');

        now = now.add(const Duration(seconds: 20));
        await calculator.observe({
          'submissions': [],
          'extendedCarb': {
            'id': 'ecarbs-after-meal',
            'carbs': requested,
            'valid': true,
            'at': openedAt
                .add(const Duration(minutes: 45))
                .millisecondsSinceEpoch,
            'duration': const Duration(hours: 2).inMilliseconds,
          },
        });
        now = now.add(const Duration(seconds: 6));
        harness.dispatchTick(now);
        await pumpEventQueue(times: 100);
        return running.timeout(const Duration(seconds: 3));
      });
      expect(next, isA<FinalizeMealExecutor>());
      await next.execute(harness.runtimeContext, context);
      expect((await db.mealDao.getMealById(1))!.status, 'summarized');
    },
  );

  test(
    'finishing without eCarbs stops a stale monitor from waiting for the meal again',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final stale = await monitorContext();
      expect(stale.activeMeal!.status, 'waiting-for-bolus');
      notifications.shownEvents.clear();

      expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
      final next = await withClock(
        Clock.fixed(end.add(const Duration(minutes: 1))),
        () => WaitForBolusExecutor().execute(harness.runtimeContext, stale),
      );

      expect(next, isA<NewMealCheckExecutor>());
      expect(notifications.shownEvents, isEmpty);
      expect((await db.mealDao.getMealById(1))!.status, 'summarized');
    },
  );

  test(
    'a meal finished without eCarbs and reopened while the monitor waits is never marked skipped',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final context = await monitorContext();
      var now = end.add(const Duration(seconds: 5));
      final next = await withClock(Clock(() => now), () async {
        final running = WaitForBolusExecutor().execute(
          harness.runtimeContext,
          context,
        );
        await pumpEventQueue(times: 150);
        expect((await db.mealDao.getMealById(1))!.status, 'waiting-for-bolus');

        expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
        // Reopened for an add-on before the stale monitor wakes up.
        await db.mealDao.updateMealStatus(1, 'eating-extra', occurredAt: now);
        now = now.add(const Duration(seconds: 6));
        harness.dispatchTick(now);
        await pumpEventQueue(times: 150);
        return running.timeout(const Duration(seconds: 3));
      });
      expect(next, isA<NewMealCheckExecutor>());
      final meal = (await db.mealDao.getMealById(1))!;
      expect(meal.status, 'eating-extra');
      expect(meal.skippedExtendedCarbs, greaterThan(0));
    },
  );

  test(
    'a stale wait does not finish a meal reopened with a settled add-on context',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final context = await monitorContext();
      var now = end.add(const Duration(seconds: 5));
      final next = await withClock(Clock(() => now), () async {
        final running = WaitForBolusExecutor().execute(
          harness.runtimeContext,
          context,
        );
        await pumpEventQueue(times: 150);
        expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
        // Reopened for an add-on whose context needs nothing more: the
        // waiter returns true for it.
        await db.mealDao.updateMealStatus(1, 'eating-extra', occurredAt: now);
        await (db.update(db.meal)..where((row) => row.id.equals(1))).write(
          MealCompanion(
            addOnBolusContext: drift.Value(
              MealAddOnBolusContext(
                originalStatus: 'eating-extra',
                eatingStartedAt: now,
                requestedAt: now,
                coveredCarbs: 42,
                statusCoveredCarbs: 42,
                reportedExtendedCarbs: 0,
                requestedCarbs: 0,
                requestedExtendedCarbs: 0,
                awaitingBolus: false,
                bolusConfirmed: true,
              ).encode(),
            ),
          ),
        );
        now = now.add(const Duration(seconds: 6));
        harness.dispatchTick(now);
        await pumpEventQueue(times: 150);
        return running.timeout(const Duration(seconds: 3));
      });
      expect(next, isA<NewMealCheckExecutor>());
      expect((await db.mealDao.getMealById(1))!.status, 'eating-extra');
    },
  );

  test(
    'a waiting meal whose request disappeared is still skipped by the monitor',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final context = await monitorContext();
      var now = end.add(const Duration(seconds: 5));
      final next = await withClock(Clock(() => now), () async {
        final running = WaitForBolusExecutor().execute(
          harness.runtimeContext,
          context,
        );
        await pumpEventQueue(times: 150);
        await db.customStatement(
          'UPDATE meal SET add_on_bolus_context=NULL WHERE id=1',
        );
        now = now.add(const Duration(minutes: 1));
        harness.dispatchTick(now);
        await pumpEventQueue(times: 150);
        return running.timeout(const Duration(seconds: 3));
      });
      expect(next, isA<NewMealCheckExecutor>());
      expect((await db.mealDao.getMealById(1))!.status, 'skipped');
    },
  );

  for (final failing in ['show', 'cancel']) {
    test('eCarbs owed at completion are matched even when the reminder fails to '
        '$failing', () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final pending = (await readMealAddOnBolusContext(db, 1))!;
      expect(pending.awaitingBolus, isFalse);
      expect(pending.requestedExtendedCarbs, greaterThan(0));
      // The notification never shows, so its observer never registers the
      // request; nothing registers it by hand either.
      if (failing == 'show') {
        notifications.enqueueShowError(StateError('notification channel gone'));
      } else {
        notifications.enqueueCancelError(
          StateError('notification channel gone'),
        );
      }

      var now = end.add(const Duration(seconds: 5));
      final result = await withClock(Clock(() => now), () async {
        final running = const MealAddOnBolusWaiter()(
          harness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        );
        await pumpEventQueue(times: 150);
        await container.read(mealCalculatorRequestControllerProvider).observe({
          'submissions': [],
          'extendedCarb': {
            'id': 'owed-ecarbs',
            'carbs': pending.requestedExtendedCarbs,
            'valid': true,
            'at': pending.requestedAt
                .add(const Duration(minutes: 45))
                .millisecondsSinceEpoch,
            'duration': const Duration(hours: 2).inMilliseconds,
          },
        });
        for (var tick = 0; tick < 5; tick++) {
          now = now.add(const Duration(minutes: 1));
          harness.dispatchTick(now);
          await pumpEventQueue(times: 100);
        }
        return running.timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => null,
        );
      });

      expect(result, isTrue);
      expect(
        (await readMealAddOnBolusContext(db, 1))!.extendedCarbsConfirmed,
        isTrue,
      );
    });
  }

  test(
    'a persisted eCarbs confirmation without a durable link does not end the wait',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final pending = (await readMealAddOnBolusContext(db, 1))!;
      expect(pending.awaitingBolus, isFalse);
      expect(pending.requestedExtendedCarbs, greaterThan(0));
      final now = end.add(const Duration(seconds: 5));
      await withClock(
        Clock.fixed(now),
        () => container
            .read(mealCalculatorRequestControllerProvider)
            .register(
              AapsBolusSuggestionNotificationEvent(
                mealId: 1,
                carbs: 0,
                extendedCarbs: pending.requestedExtendedCarbs,
                extendedCarbsAreAdditional: true,
                extendedCarbsDelayMinutes: 0,
                extendedCarbsDurationMinutes: 120,
              ),
            ),
      );
      // Confirmed by a version that kept no links, with no entry in sight.
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          addOnBolusContext: drift.Value(
            pending.copyWith(extendedCarbsConfirmed: true).encode(),
          ),
        ),
      );

      final result = await withClock(Clock.fixed(now), () async {
        final running = const MealAddOnBolusWaiter()(
          harness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        );
        await pumpEventQueue(times: 150);
        return running.timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => null,
        );
      });

      expect(result, isNull, reason: 'the monitor keeps waiting for eCarbs');
      expect(
        (await readMealAddOnBolusContext(db, 1))!.extendedCarbsConfirmed,
        isFalse,
      );
    },
  );

  test(
    'a persisted eCarbs confirmation without links is not trusted after the request was lost',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final pending = (await readMealAddOnBolusContext(db, 1))!;
      expect(pending.requestedExtendedCarbs, greaterThan(0));
      // After a restore or lost preferences no calculator request exists,
      // yet the context still claims confirmed eCarbs without any link.
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          addOnBolusContext: drift.Value(
            pending.copyWith(extendedCarbsConfirmed: true).encode(),
          ),
        ),
      );

      final now = end.add(const Duration(seconds: 5));
      final result = await withClock(Clock.fixed(now), () async {
        final running = const MealAddOnBolusWaiter()(
          harness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        );
        await pumpEventQueue(times: 150);
        return running.timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => null,
        );
      });

      expect(result, isNull, reason: 'the monitor keeps waiting for eCarbs');
      expect(
        (await readMealAddOnBolusContext(db, 1))!.extendedCarbsConfirmed,
        isFalse,
      );
    },
  );

  test(
    'the monitor keeps waiting when withdrawing a stale confirmation fails',
    () async {
      final wizardAt = start.add(const Duration(seconds: 10));
      await db.customStatement(
        "INSERT INTO bolus_wizard (local_id,source,created_at,carbs) VALUES ('init','aaps',?,42)",
        [wizardAt.millisecondsSinceEpoch],
      );
      await seedDeliveredMealBolus(db, wizardAt);
      await db.mealWizardLinkDao.link(
        mealId: 1,
        localWizardId: 'init',
        relationType: 'initial',
      );
      final end = start.add(const Duration(minutes: 20));
      final draft = await addOnDraft(db);
      await withClock(
        Clock.fixed(end),
        () => container
            .read(completeMealUseCaseProvider)
            .call(
              draft: draft,
              choice: inferMealCompletionChoice(draft),
              endedAt: end,
            ),
      );
      final pending = (await readMealAddOnBolusContext(db, 1))!;
      final now = end.add(const Duration(seconds: 5));
      final failing = MealCalculatorRequestController(
        now: () => now,
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: MealCalculatorStateUseCase(db).readContext,
        projectExtendedConfirmation: (_, _, _, _) async =>
            throw StateError('database busy'),
        linkExtendedCarbs: (_, _, _, _, _, _) async =>
            throw StateError('database busy'),
        onError: (_, _) {},
      );
      final child = ProviderContainer(
        parent: container,
        overrides: [
          mealCalculatorRequestControllerProvider.overrideWithValue(failing),
        ],
      );
      final childHarness = FakeRuntimeHarness(container: child);
      addTearDown(() {
        childHarness.cancel();
        child.dispose();
      });
      await failing.register(
        AapsBolusSuggestionNotificationEvent(
          mealId: 1,
          carbs: 0,
          extendedCarbs: pending.requestedExtendedCarbs,
          extendedCarbsAreAdditional: true,
          extendedCarbsDelayMinutes: 0,
          extendedCarbsDurationMinutes: 120,
        ),
      );
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          addOnBolusContext: drift.Value(
            pending.copyWith(extendedCarbsConfirmed: true).encode(),
          ),
        ),
      );

      final result = await withClock(Clock.fixed(now), () async {
        final running = const MealAddOnBolusWaiter()(
          childHarness.runtimeContext,
          await monitorContext(),
          remindImmediately: false,
        );
        await pumpEventQueue(times: 150);
        return running.timeout(
          const Duration(milliseconds: 300),
          onTimeout: () => null,
        );
      });

      expect(result, isNull, reason: 'the stale confirmation is not trusted');
    },
  );
}
