import 'dart:async';

import 'package:clock/clock.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:diabeatthis/core/data_sources/local_mirror/services/local_mirror_writer.dart';
import 'package:diabeatthis/core/domain/model/extended_carb.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' show DatabaseImpl;
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:diabeatthis/features/meals/data/domain/use_cases/link_meal_extended_carb.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_extended_carb_choices_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final openedAt = DateTime.utc(2026, 1, 1, 12);
  final request = MealCalculatorRequest(
    event: const AapsBolusSuggestionNotificationEvent(
      mealId: 1,
      carbs: 20,
      extendedCarbs: 12,
      extendedCarbsDelayMinutes: 45,
      extendedCarbsDurationMinutes: 120,
    ),
    openedAt: openedAt,
    evidence: {'submissions': []},
  );

  ExtendedCarb entry(int grams, int delay, {int duration = 120}) =>
      ExtendedCarb(
        externalId: null,
        createdAt: openedAt.add(Duration(minutes: delay)),
        carbs: grams,
        duration: Duration(minutes: duration).inMilliseconds,
      );

  ExtendedCarb? suggest(List<ExtendedCarb> entries) =>
      suggestMealExtendedCarb((request: request, entries: entries));

  test(
    'suggests a unique entry with the expected grams and a different schedule',
    () {
      final early = entry(12, 30);
      expect(suggest([early, entry(10, 52)]), early);
      final shorter = entry(12, 45, duration: 90);
      expect(suggest([shorter]), shorter);
    },
  );

  test(
    'does not suggest mismatched amounts, old entries or ambiguous matches',
    () {
      expect(suggest([entry(11, 30)]), isNull);
      expect(suggest([entry(12, 10)]), isNull);
      expect(suggest([entry(12, 30), entry(12, 45)]), isNull);
      expect(suggest([entry(12, 45)]), isNull);
    },
  );

  test(
    'manual selection accepts a different start and duration with mirroring off',
    () async {
      final previous = SharedPreferencesAsyncPlatform.instance;
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final state = MealCalculatorStateUseCase(db);
      final openedAt = DateTime.fromMillisecondsSinceEpoch(
        clock.now().millisecondsSinceEpoch,
      );
      await db.customStatement(
        "INSERT INTO meal (id, name, planned_at, status) VALUES (1, 'Meal', ?, 'bolused-waiting')",
        [openedAt.millisecondsSinceEpoch],
      );
      final controller = MealCalculatorRequestController(
        store: PreferencesMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        readManualExtendedCarbs: state.readManualExtendedCarbs,
        readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
        linkExtendedCarbs: state.linkExtendedCarbs,
        projectExtendedConfirmation: (_, _, _, _) async {},
        onError: (error, stack) => Error.throwWithStackTrace(error, stack),
      );
      addTearDown(controller.dispose);
      await controller.register(request.event, openedAt: openedAt);
      final actual = entry(
        12,
        10,
        duration: 90,
      ).copyWith(createdAt: openedAt.add(const Duration(minutes: 10)));
      await controller.observe({
        'submissions': [],
        'extendedCarb': {
          'at': actual.createdAt.millisecondsSinceEpoch,
          'carbs': actual.carbs,
          'duration': actual.duration,
          'valid': true,
        },
      });
      final choices = (await readMealExtendedCarbChoices(db, 1))!;
      expect(choices.entries.single, actual);
      expect(suggestMealExtendedCarb(choices), isNull);
      expect(
        await linkMealExtendedCarb(db, 1, choices.request, actual),
        isTrue,
      );
      expect(await controller.hasPendingScheduledExtendedCarbs(1), isFalse);
      expect(
        (await db.select(db.mealExtendedCarbLink).getSingle()).durationMinutes,
        90,
      );
    },
  );

  test(
    'the prompt refreshes when an off-schedule receipt reaches the mirror',
    () async {
      final previous = SharedPreferencesAsyncPlatform.instance;
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final openedAt = DateTime.fromMillisecondsSinceEpoch(
        clock.now().subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
      );
      final storedRequest = MealCalculatorRequest(
        event: request.event,
        openedAt: openedAt,
        evidence: {'submissions': []},
      );
      await PreferencesMealCalculatorRequestStore().write([
        storedRequest.toJson(),
      ]);

      var next = Completer<MealExtendedCarbChoices?>();
      final subscription = container.listen(
        mealExtendedCarbChoicesProvider(1),
        (_, value) {
          if (next.isCompleted) return;
          switch (value) {
            case AsyncData(:final value):
              next.complete(value);
            case AsyncError(:final error, :final stackTrace):
              next.completeError(error, stackTrace);
            default:
              break;
          }
        },
        fireImmediately: true,
      );
      addTearDown(subscription.close);
      expect((await next.future)!.entries, isEmpty);

      next = Completer();
      final writer = LocalMirrorWriter(db.localMirrorDao);
      final offSchedule = entry(
        12,
        65,
      ).copyWith(createdAt: openedAt.add(const Duration(minutes: 65)));
      await writer.mirrorTreatments([offSchedule], TreatmentsSource.aaps);
      expect(suggestMealExtendedCarb((await next.future)!), offSchedule);

      next = Completer();
      await writer.mirrorTreatments([
        offSchedule.copyWith(isValid: false),
      ], TreatmentsSource.aaps);
      expect((await next.future)!.entries, isEmpty);
    },
  );
}
