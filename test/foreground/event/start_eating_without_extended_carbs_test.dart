import 'package:diabeatthis/common/meal/calculator/calculator_request_command.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller_provider.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/core/notifications/providers/notifications_controller_provider.dart';
import 'package:diabeatthis/foreground/event/external/external_event_handler.dart';
import 'package:diabeatthis/foreground/event/external/notification/notification_response_event_handler.dart';
import 'package:diabeatthis/foreground/event/internal/meal_started_without_extended_carbs.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../utils/fake_notifications_controller.dart';
import '../utils/fake_runtime_harness.dart';

void main() {
  late DatabaseImpl db;
  late MealCalculatorRequestController calculator;
  late ProviderContainer container;
  late FakeRuntimeHarness harness;
  late int mealId;

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    calculator = MealCalculatorRequestController(
      store: MemoryMealCalculatorRequestStore(),
      publishWindow: (_, _) async {},
      readContext: (_) async => null,
      projectExtendedConfirmation: (_, _, _, _) async {},
      onError: (error, stack) => Error.throwWithStackTrace(error, stack),
    );
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        mealCalculatorRequestControllerProvider.overrideWithValue(calculator),
        notificationsControllerForegroundProvider.overrideWithValue(
          FakeNotificationsController(),
        ),
      ],
    );
    harness = FakeRuntimeHarness(container: container);
    mealId = await db
        .into(db.meal)
        .insert(
          MealCompanion.insert(
            name: 'Żurek',
            plannedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
    await db.mealDao.updateMealStatus(mealId, 'bolused-waiting');
    await calculator.register(
      AapsBolusSuggestionNotificationEvent(
        mealId: mealId,
        carbs: 15,
        extendedCarbs: 25,
        extendedCarbsDelayMinutes: 45,
        extendedCarbsDurationMinutes: 120,
      ),
    );
  });

  tearDown(() async {
    harness.cancel();
    calculator.dispose();
    container.dispose();
    await db.close();
  });

  Future<String?> status() async =>
      (await db.mealDao.getMealById(mealId))?.status;

  test('plain eating confirmation still waits for planned eCarbs', () async {
    final started = await NotificationResponseEventHandler().startEating(
      mealId,
      harness.runtimeContext,
    );

    expect(started, isFalse);
    expect(await status(), 'bolused-waiting');
    expect(await calculator.hasPendingScheduledExtendedCarbs(mealId), isTrue);
  });

  test(
    'eating without eCarbs starts the meal and closes the eCarbs request',
    () async {
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      expect(await status(), 'waited-eating');
      expect(
        await calculator.hasPendingScheduledExtendedCarbs(mealId),
        isFalse,
      );
    },
  );

  test(
    'eating without eCarbs records the unentered grams as skipped',
    () async {
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      final meal = (await db.mealDao.getMealById(mealId))!;
      expect(meal.skippedExtendedCarbs, 25);
      // The first request has no persisted context and so no request time;
      // the skip time ends it.
      expect(meal.skippedExtendedCarbsRequestAt, isNotNull);
    },
  );

  test(
    'eating without eCarbs ends the first request even when none was matched',
    () async {
      // E.g. after a restart, before the monitor registered the request.
      await calculator.dismissAfterManualContinuation(mealId);
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      final meal = (await db.mealDao.getMealById(mealId))!;
      expect(meal.status, 'waited-eating');
      expect(meal.skippedExtendedCarbs, isNull);
      expect(meal.skippedExtendedCarbsRequestAt, isNotNull);
    },
  );

  test(
    'eating without the rest of the eCarbs skips only what is missing',
    () async {
      await db.customStatement(
        'INSERT INTO meal_extended_carb_link '
        '(meal_id, entry_created_at, request_at, grams, duration_minutes) '
        'VALUES (?, ?, NULL, 10, 120)',
        [mealId, DateTime.now().millisecondsSinceEpoch],
      );
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      expect((await db.mealDao.getMealById(mealId))!.skippedExtendedCarbs, 15);
    },
  );

  test(
    'a skipped start does not record eCarbs when eating cannot start',
    () async {
      await db.mealDao.updateMealStatus(mealId, 'summarized');
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      expect(
        (await db.mealDao.getMealById(mealId))!.skippedExtendedCarbs,
        isNull,
      );
    },
  );

  test(
    'eating does not start when the skipped eCarbs cannot be recorded',
    () async {
      await db.customStatement(
        'CREATE TRIGGER fail_skip BEFORE UPDATE OF skipped_extended_carbs '
        "ON meal BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      );
      ExternalEventHandler(harness.runtimeContext).handle(
        MealStartedWithoutExtendedCarbs(mealId).toExternalAppEventJson(),
      );
      await pumpEventQueue(times: 50);

      expect(await status(), 'bolused-waiting');
      expect(await calculator.hasPendingScheduledExtendedCarbs(mealId), isTrue);
    },
  );

  test('an instruction for an ended request is not registered again', () async {
    // The request it was built for is gone: this meal has no context now.
    await calculator.register(
      AapsBolusSuggestionNotificationEvent(
        mealId: mealId + 1,
        carbs: 0,
        extendedCarbs: 10,
        extendedCarbsDelayMinutes: 45,
        extendedCarbsDurationMinutes: 120,
      ),
      matchContext: true,
      expectedRequestAt: DateTime(2026, 12, 7, 12, 30),
    );

    expect(
      await calculator.hasPendingScheduledExtendedCarbs(mealId + 1),
      isFalse,
    );
  });

  test('a calculator opened for a request that ended meanwhile is not '
      'registered', () async {
    ExternalEventHandler(harness.runtimeContext).handle(
      CalculatorRequestCommand(
        event: AapsBolusSuggestionNotificationEvent(
          mealId: mealId + 1,
          carbs: 0,
          extendedCarbs: 10,
          extendedCarbsAreAdditional: true,
          openMealRequestAt: DateTime(2026, 12, 7, 12, 30),
          extendedCarbsDelayMinutes: 45,
          extendedCarbsDurationMinutes: 120,
        ),
        sessionId: 'pip-1',
        openedAt: DateTime(2026, 12, 7, 12, 31),
      ).toExternalAppEventJson(),
    );
    await pumpEventQueue(times: 50);

    expect(
      await calculator.hasPendingScheduledExtendedCarbs(mealId + 1),
      isFalse,
    );
  });
}
