import 'package:clock/clock.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_evidence.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:diabeatthis/core/data_sources/local_mirror/services/local_mirror_writer.dart';
import 'package:diabeatthis/core/domain/model/extended_carb.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' hide ExtendedCarb;
import 'package:diabeatthis/core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final opened = DateTime(2026, 11, 3, 12);
  final wizardAt = opened.add(const Duration(seconds: 10));
  final entryAt = wizardAt.add(const Duration(minutes: 45));
  AapsBolusSuggestionNotificationEvent event(int mealId) =>
      AapsBolusSuggestionNotificationEvent(
        mealId: mealId,
        carbs: 30,
        extendedCarbs: 15,
        extendedCarbsDelayMinutes: 45,
        extendedCarbsDurationMinutes: 120,
      );
  Map<String, dynamic> evidence({
    String? id,
    bool valid = true,
    Duration duration = const Duration(hours: 2),
  }) => {
    'submissions': [
      {
        'at': wizardAt.millisecondsSinceEpoch,
        'carbs': 30,
        'valid': true,
        'complete': true,
      },
    ],
    'extendedCarb': {
      'id': id,
      'at': entryAt.millisecondsSinceEpoch,
      'carbs': 15,
      'duration': duration.inMilliseconds,
      'valid': valid,
    },
  };

  late DatabaseImpl db;
  late MealCalculatorStateUseCase state;

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    state = MealCalculatorStateUseCase(db);
    await db.customStatement(
      "INSERT INTO meal (id,name,planned_at,status) VALUES (1,'Lunch',?,'bolused-eating'),(2,'Snack',?,'bolused-eating')",
      [opened.millisecondsSinceEpoch, opened.millisecondsSinceEpoch],
    );
  });
  tearDown(() => db.close());

  MealCalculatorRequestController controller({
    MemoryMealCalculatorRequestStore? store,
  }) => MealCalculatorRequestController(
    now: () => wizardAt.add(const Duration(minutes: 46)),
    store: store ?? MemoryMealCalculatorRequestStore(),
    publishWindow: (_, _) async {},
    readContext: state.readContext,
    isMealRelevant: state.isMealRelevant,
    projectExtendedConfirmation: (_, _, _, _) async =>
        fail('the link transaction owns the confirmation'),
    readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
    readManualExtendedCarbs: state.readManualExtendedCarbs,
    extendedCarbsSkipped: state.extendedCarbsSkipped,
    linkExtendedCarbs: state.linkExtendedCarbs,
    onError: (error, _) => fail('$error'),
  );

  Future<List<MealExtendedCarbLinkData>> links() =>
      db.select(db.mealExtendedCarbLink).get();

  test('tracker ignores entries claimed elsewhere and exposes matches', () {
    final tracker = MealCalculatorEvidence(event: event(1), openedAt: opened);
    tracker.update(evidence());
    expect(tracker.extendedCarbsConfirmed, isTrue);
    expect(
      tracker.scheduledExtendedCarbRows.single['at'],
      entryAt.millisecondsSinceEpoch,
    );

    tracker.update({
      ...evidence(),
      'claimedExtendedCarbs': [entryAt.millisecondsSinceEpoch],
    });
    expect(tracker.extendedCarbsConfirmed, isFalse);
    expect(tracker.scheduledExtendedCarbRows, isEmpty);
  });

  test(
    'an early eCarbs entry can be linked manually and invalidated',
    () async {
      final calculator = controller();
      await db.mealDao.updateMealStatus(1, 'bolused-waiting');
      await calculator.register(event(1), openedAt: opened);
      final early = ExtendedCarb(
        externalId: 'early',
        createdAt: wizardAt.add(const Duration(minutes: 30)),
        carbs: 15,
        duration: const Duration(hours: 2).inMilliseconds,
      );
      final receipt = {
        ...(evidence()['extendedCarb'] as Map),
        'id': early.externalId,
        'at': early.createdAt.millisecondsSinceEpoch,
      };
      await calculator.observe({...evidence(), 'extendedCarb': receipt});
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
      expect(await links(), isEmpty);

      expect(
        await state.linkManualExtendedCarb(1, null, opened, early),
        isTrue,
      );
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
      expect((await links()).single.manual, isTrue);

      final restarted = controller();
      await restarted.register(event(1), openedAt: opened);
      expect(await restarted.hasPendingScheduledExtendedCarbs(1), isFalse);

      await restarted.register(event(2), openedAt: opened);
      await db.mealDao.updateMealStatus(2, 'bolused-waiting');
      expect(
        await state.linkManualExtendedCarb(2, null, opened, early),
        isFalse,
      );

      await restarted.observe({
        ...evidence(),
        'extendedCarb': {...receipt, 'valid': false},
      });
      expect(await links(), isEmpty);
      expect(await restarted.hasPendingScheduledExtendedCarbs(1), isTrue);
    },
  );

  test(
    'a restarted monitor reads mirror edits and invalidations by linked start',
    () async {
      final store = MemoryMealCalculatorRequestStore();
      final first = controller(store: store);
      final entry = ExtendedCarb(
        externalId: 'off-schedule',
        createdAt: wizardAt.add(const Duration(minutes: 25)),
        carbs: 15,
        duration: const Duration(hours: 2).inMilliseconds,
      );
      final writer = LocalMirrorWriter(db.localMirrorDao);
      await db.mealDao.updateMealStatus(1, 'bolused-waiting');
      await first.register(event(1), openedAt: opened);
      await writer.mirrorTreatments([entry], TreatmentsSource.aaps);
      expect(
        await state.linkManualExtendedCarb(1, null, opened, entry),
        isTrue,
      );
      expect(await first.hasPendingScheduledExtendedCarbs(1), isFalse);
      first.dispose();

      await writer.mirrorTreatments([
        entry.copyWith(carbs: 7),
      ], TreatmentsSource.aaps);
      final restarted = controller(store: store);
      expect(await restarted.hasPendingScheduledExtendedCarbs(1), isTrue);
      expect((await links()).single.grams, 7);
      restarted.dispose();

      await writer.mirrorTreatments([
        entry.copyWith(isValid: false),
      ], TreatmentsSource.aaps);
      final afterInvalidation = controller(store: store);
      expect(
        await afterInvalidation.hasPendingScheduledExtendedCarbs(1),
        isTrue,
      );
      expect(await links(), isEmpty);
      expect(
        await db.localMirrorDao.getExtendedCarbsBetween(
          entry.createdAt,
          entry.createdAt,
        ),
        isEmpty,
      );
      expect(
        (await db.localMirrorDao.getExtendedCarbsBetween(
          entry.createdAt,
          entry.createdAt,
          includeInvalidated: true,
        )).single.isValid,
        isFalse,
      );
    },
  );

  test(
    'the mirror read uses the calculator time used by the matcher',
    () async {
      final lateCalculator = opened.add(const Duration(minutes: 12));
      final actualStart = lateCalculator.add(const Duration(minutes: 45));
      final calculator = MealCalculatorRequestController(
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        projectExtendedConfirmation: (_, _, _, _) async {},
        readExtendedReceipts: (start, end) async =>
            actualStart.isBefore(start) || actualStart.isAfter(end)
            ? []
            : [
                {
                  ...(evidence()['extendedCarb'] as Map<String, dynamic>),
                  'at': actualStart.millisecondsSinceEpoch,
                },
              ],
        onError: (error, _) => fail('$error'),
      );
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe({
        'submissions': [
          {
            'at': lateCalculator.millisecondsSinceEpoch,
            'carbs': 30,
            'valid': true,
            'complete': true,
          },
        ],
      });
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
    },
  );

  test(
    'a matched entry is linked once, also after its Nightscout ID arrives',
    () async {
      final first = controller();
      await first.register(event(1), openedAt: opened);
      await first.observe(evidence());
      expect(await first.hasPendingScheduledExtendedCarbs(1), isFalse);

      await first.observe(evidence(id: 'ns-1'));
      final link = (await links()).single;
      expect(link.mealId, 1);
      expect(link.entryCreatedAt, entryAt.millisecondsSinceEpoch);
      expect(link.externalId, 'ns-1');
      expect(link.requestAt, isNull);
      expect(link.grams, 15);
      expect(link.durationMinutes, 120);
    },
  );

  test(
    'an entry linked to one meal never confirms another, also after restart',
    () async {
      final first = controller();
      await first.register(event(1), openedAt: opened);
      await first.observe(evidence(id: 'ns-1'));

      // A new controller stands for a restarted foreground service.
      final restarted = controller();
      await restarted.register(event(2), openedAt: opened);
      await restarted.observe(evidence(id: 'ns-1'));
      expect(await restarted.hasPendingScheduledExtendedCarbs(2), isTrue);
      expect((await links()).single.mealId, 1);
    },
  );

  test(
    'an add-on request of the same meal does not reuse the first entry',
    () async {
      final calculator = controller();
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence());
      expect((await links()).single.requestAt, isNull);

      final addOn = MealAddOnBolusContext(
        originalStatus: 'eating-extra',
        eatingStartedAt: opened,
        requestedAt: opened,
        coveredCarbs: 0,
        statusCoveredCarbs: 0,
        reportedExtendedCarbs: 15,
        requestedCarbs: 30,
        requestedExtendedCarbs: 15,
        awaitingBolus: true,
        bolusConfirmed: false,
      );
      await db.mealDao.writeMeal(
        1,
        MealCompanion(addOnBolusContext: Value(addOn.encode())),
      );
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence());
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
      expect((await state.readContext(1))!.extendedCarbsConfirmed, isFalse);
      expect((await links()).single.requestAt, isNull);
    },
  );

  test(
    'an invalidated entry is unlinked while the meal is open, kept after',
    () async {
      final calculator = controller();
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence(id: 'ns-1'));
      await calculator.observe(evidence(id: 'ns-1', valid: false));
      expect(await links(), isEmpty);
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);

      await calculator.observe(evidence(id: 'ns-1'));
      expect(await links(), hasLength(1));
      await db.mealDao.updateMealStatus(1, 'summarized');
      await calculator.observe(evidence(id: 'ns-1', valid: false));
      expect(
        await links(),
        hasLength(1),
        reason: 'an ended meal keeps its links for later analysis',
      );
    },
  );

  test('a conflicting link keeps the request open', () async {
    await db.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (2,?,15,120)',
      [entryAt.millisecondsSinceEpoch],
    );
    final calculator = MealCalculatorRequestController(
      now: () => wizardAt.add(const Duration(minutes: 46)),
      store: MemoryMealCalculatorRequestStore(),
      publishWindow: (_, _) async {},
      readContext: state.readContext,
      projectExtendedConfirmation: (_, _, _, _) async {},
      // A stale claim read must not let the transaction double-link.
      readClaimedExtendedCarbs: (_, _) async => const {},
      linkExtendedCarbs: state.linkExtendedCarbs,
      onError: (error, _) => fail('$error'),
    );
    await calculator.register(event(1), openedAt: opened);
    await calculator.observe(evidence());
    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
    expect((await links()).single.mealId, 2);
  });

  MealAddOnBolusContext confirmedContext() => MealAddOnBolusContext(
    originalStatus: 'eating-extra',
    eatingStartedAt: opened,
    requestedAt: opened,
    coveredCarbs: 30,
    statusCoveredCarbs: 30,
    reportedExtendedCarbs: 15,
    requestedCarbs: 30,
    requestedExtendedCarbs: 15,
    awaitingBolus: false,
    bolusConfirmed: true,
    extendedCarbsConfirmed: true,
  );

  test(
    'rebuilding the request without evidence keeps the entry with its meal',
    () async {
      final calculator = controller();
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence(id: 'ns-1'));
      // A later observation without the entry, then changed requirements,
      // leave the rebuilt request with no evidence of it at all.
      await calculator.observe({'submissions': evidence()['submissions']});
      await calculator.register(
        const AapsBolusSuggestionNotificationEvent(
          mealId: 1,
          carbs: 25,
          extendedCarbs: 15,
          extendedCarbsDelayMinutes: 45,
          extendedCarbsDurationMinutes: 120,
        ),
        openedAt: opened,
        refreshRequirements: true,
      );
      await calculator.refresh();
      expect((await links()).single.mealId, 1);

      await calculator.register(event(2), openedAt: opened);
      await calculator.observe(evidence(id: 'ns-1'));
      expect(await calculator.hasPendingScheduledExtendedCarbs(2), isTrue);
      expect((await links()).single.mealId, 1);
    },
  );

  test('a conflict withdraws an earlier persisted confirmation', () async {
    await db.mealDao.writeMeal(
      1,
      MealCompanion(
        status: const Value('waiting-for-bolus'),
        addOnBolusContext: Value(confirmedContext().encode()),
      ),
    );
    await db.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (2,?,15,120)',
      [entryAt.millisecondsSinceEpoch],
    );
    final calculator = MealCalculatorRequestController(
      now: () => wizardAt.add(const Duration(minutes: 46)),
      store: MemoryMealCalculatorRequestStore(),
      publishWindow: (_, _) async {},
      readContext: state.readContext,
      projectExtendedConfirmation: state.projectExtendedConfirmation,
      // The mirror already holds the entry when the request is registered,
      // as after an upgrade from a version that confirmed without links.
      readExtendedReceipts: (_, _) async => [
        {
          ...evidence()['extendedCarb'] as Map<String, dynamic>,
          'observedAt': wizardAt.millisecondsSinceEpoch,
        },
      ],
      readClaimedExtendedCarbs: (_, _) async => const {},
      linkExtendedCarbs: state.linkExtendedCarbs,
      onError: (error, _) => fail('$error'),
    );
    await calculator.register(event(1), openedAt: opened);
    expect((await state.readContext(1))!.extendedCarbsConfirmed, isFalse);
    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
  });

  test(
    'a failed link write withdraws an earlier persisted confirmation',
    () async {
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          status: const Value('waiting-for-bolus'),
          addOnBolusContext: Value(confirmedContext().encode()),
        ),
      );
      final errors = <Object>[];
      final calculator = MealCalculatorRequestController(
        now: () => wizardAt.add(const Duration(minutes: 46)),
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        projectExtendedConfirmation: state.projectExtendedConfirmation,
        readClaimedExtendedCarbs: (_, _) async => const {},
        linkExtendedCarbs: (_, _, _, _, _, _) async =>
            throw StateError('database busy'),
        onError: (error, _) => errors.add(error),
      );
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence());
      expect(errors, isNotEmpty);
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
      expect((await state.readContext(1))!.extendedCarbsConfirmed, isFalse);
    },
  );

  MealAddOnBolusContext pendingExtendedContext() => MealAddOnBolusContext(
    originalStatus: 'bolused-eating',
    eatingStartedAt: opened,
    requestedAt: opened,
    coveredCarbs: 30,
    statusCoveredCarbs: 30,
    reportedExtendedCarbs: 15,
    requestedCarbs: 0,
    requestedExtendedCarbs: 15,
    awaitingBolus: false,
    bolusConfirmed: true,
  );
  const extendedOnly = AapsBolusSuggestionNotificationEvent(
    mealId: 1,
    carbs: 0,
    extendedCarbs: 15,
    extendedCarbsAreAdditional: true,
    extendedCarbsDelayMinutes: 45,
    extendedCarbsDurationMinutes: 120,
  );

  test(
    'finishing without eCarbs closes the request and frees later entries',
    () async {
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          status: const Value('waiting-for-bolus'),
          addOnBolusContext: Value(pendingExtendedContext().encode()),
        ),
      );
      final closed = <String>[];
      final calculator = MealCalculatorRequestController(
        now: () => wizardAt.add(const Duration(minutes: 46)),
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        isMealRelevant: state.isMealRelevant,
        extendedCarbsSkipped: state.extendedCarbsSkipped,
        closeWindow: (session) async => closed.add(session),
        projectExtendedConfirmation: state.projectExtendedConfirmation,
        readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
        linkExtendedCarbs: state.linkExtendedCarbs,
        onError: (error, _) => fail('$error'),
      );
      await calculator.register(extendedOnly, sessionId: 'pip');
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);

      expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
      await calculator.dismissAfterManualContinuation(1);
      expect(closed, ['pip'], reason: 'the eCarbs window must close');

      // An entry made afterwards, e.g. for the next meal, stays free.
      await calculator.observe(evidence());
      expect(await links(), isEmpty);
    },
  );

  test('an ended request never links new entries', () async {
    // The contextual request finished without its eCarbs must not claim an
    // entry.
    await db.mealDao.writeMeal(
      1,
      MealCompanion(
        status: const Value('summarized'),
        skippedExtendedCarbs: const Value(15),
        skippedExtendedCarbsRequestAt: Value(opened.millisecondsSinceEpoch),
      ),
    );
    expect(
      await state.linkExtendedCarbs(1, opened, 15, true, [
        evidence()['extendedCarb'] as Map<String, dynamic>,
      ], const {}),
      isFalse,
    );
    await db.mealDao.updateMealStatus(2, 'skipped');
    expect(
      await state.linkExtendedCarbs(2, null, 15, true, [
        evidence()['extendedCarb'] as Map<String, dynamic>,
      ], const {}),
      isFalse,
    );
    expect(await links(), isEmpty);
  });

  test('an entry owned by another meal never reports a surplus', () async {
    await db.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,grams,duration_minutes) VALUES (2,?,15,120)',
      [entryAt.millisecondsSinceEpoch],
    );
    final surplus = <int>[];
    final calculator = MealCalculatorRequestController(
      now: () => wizardAt.add(const Duration(minutes: 46)),
      store: MemoryMealCalculatorRequestStore(),
      publishWindow: (_, _) async {},
      readContext: state.readContext,
      projectExtendedConfirmation: (_, _, _, _) async {},
      onTreatmentSurplus: (id) async => surplus.add(id),
      // A failed or stale claim read lets the tracker count the entry.
      readClaimedExtendedCarbs: (_, _) async => const {},
      linkExtendedCarbs: state.linkExtendedCarbs,
      onError: (error, _) => fail('$error'),
    );
    await calculator.register(
      const AapsBolusSuggestionNotificationEvent(
        mealId: 1,
        carbs: 30,
        extendedCarbs: 10,
        extendedCarbsDelayMinutes: 45,
        extendedCarbsDurationMinutes: 120,
      ),
      openedAt: opened,
    );
    await calculator.observe(evidence());
    expect(surplus, isEmpty);
    expect((await links()).single.mealId, 2);
  });

  test(
    'an entry whose duration was changed in AAPS is unlinked while open',
    () async {
      final calculator = controller();
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence(id: 'ns-1'));
      expect(await links(), hasLength(1));

      await calculator.observe(
        evidence(id: 'ns-1', duration: const Duration(hours: 1)),
      );
      expect(await links(), isEmpty);
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);

      // The entry can now serve the meal it really belongs to.
      await calculator.register(
        const AapsBolusSuggestionNotificationEvent(
          mealId: 2,
          carbs: 30,
          extendedCarbs: 15,
          extendedCarbsDelayMinutes: 45,
          extendedCarbsDurationMinutes: 60,
        ),
        openedAt: opened,
      );
      await calculator.observe(
        evidence(id: 'ns-1', duration: const Duration(hours: 1)),
      );
      expect((await links()).single.mealId, 2);
    },
  );

  test(
    'an earlier skip does not end a later request summarized while pending',
    () async {
      final later = opened.add(const Duration(minutes: 5));
      // eCarbs of an earlier stage were skipped; an add-on then asked again
      // and plain summarization cleared its context while still pending.
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          status: const Value('summarized'),
          skippedExtendedCarbs: const Value(15),
          skippedExtendedCarbsRequestAt: Value(opened.millisecondsSinceEpoch),
        ),
      );
      expect(
        await state.linkExtendedCarbs(1, later, 15, true, [
          evidence()['extendedCarb'] as Map<String, dynamic>,
        ], const {}),
        isTrue,
      );
      expect(await state.extendedCarbsSkipped(1, later, later), isFalse);
      expect(await state.extendedCarbsSkipped(1, opened, opened), isTrue);
    },
  );

  test(
    'a legacy confirmation without links is relinked from the mirror',
    () async {
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          status: const Value('waiting-for-bolus'),
          addOnBolusContext: Value(confirmedContext().encode()),
        ),
      );
      final withdrawn = await state.withdrawUnlinkedExtendedConfirmation(
        1,
        opened,
        15,
      );
      expect(withdrawn, isTrue);
      final calculator = MealCalculatorRequestController(
        now: () => wizardAt.add(const Duration(minutes: 46)),
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        projectExtendedConfirmation: state.projectExtendedConfirmation,
        // After an upgrade or restore the entry is already in the mirror.
        readExtendedReceipts: (_, _) async => [
          {
            ...evidence()['extendedCarb'] as Map<String, dynamic>,
            'observedAt': wizardAt.millisecondsSinceEpoch,
          },
        ],
        readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
        linkExtendedCarbs: state.linkExtendedCarbs,
        onError: (error, _) => fail('$error'),
      );
      await calculator.register(event(1), openedAt: opened);
      final link = (await links()).single;
      expect(link.mealId, 1);
      expect(link.requestAt, opened.millisecondsSinceEpoch);
      expect((await state.readContext(1))!.extendedCarbsConfirmed, isTrue);
      expect(
        await state.withdrawUnlinkedExtendedConfirmation(1, opened, 15),
        isFalse,
      );
    },
  );

  test(
    'skipping an extra serving keeps eating and closes only its request',
    () async {
      final context = confirmedContext().copyWith(
        extendedCarbsConfirmed: false,
      );
      await db.mealDao.updateMealStatus(1, 'eating-extra');
      await db.mealDao.writeMeal(
        1,
        MealCompanion(addOnBolusContext: Value(context.encode())),
      );
      final calculator = controller();
      await calculator.register(event(1), openedAt: opened);
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isTrue);
      expect(
        await db.mealDao.skipPendingExtendedCarbs(
          1,
          keepEating: true,
          expectedRequestAt: opened.add(const Duration(minutes: 1)),
        ),
        isFalse,
      );
      expect(
        await db.mealDao.skipPendingExtendedCarbs(
          1,
          keepEating: true,
          expectedRequestAt: opened,
        ),
        isTrue,
      );
      await calculator.dismissAfterManualContinuation(1);
      await calculator.register(event(1), openedAt: opened);
      await calculator.observe(evidence());
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
      expect(await links(), isEmpty);
      final meal = (await db.mealDao.getMealById(1))!;
      expect(meal.status, 'eating-extra');
      expect(meal.skippedExtendedCarbs, 15);
      expect((await state.readContext(1))!.requestedExtendedCarbs, 0);
    },
  );

  test('skipping records only the eCarbs not yet entered', () async {
    await db.mealDao.writeMeal(
      1,
      MealCompanion(
        status: const Value('waiting-for-bolus'),
        addOnBolusContext: Value(pendingExtendedContext().encode()),
      ),
    );
    await db.customStatement(
      'INSERT INTO meal_extended_carb_link (meal_id,entry_created_at,request_at,grams,duration_minutes) VALUES (1,?,?,10,120)',
      [entryAt.millisecondsSinceEpoch, opened.millisecondsSinceEpoch],
    );
    expect(await db.mealDao.skipPendingExtendedCarbs(1), isTrue);
    expect((await db.mealDao.getMealById(1))!.skippedExtendedCarbs, 5);
  });

  MealCalculatorRequestController mirrorController(
    List<Map<String, dynamic>> mirror,
  ) => MealCalculatorRequestController(
    now: () => wizardAt.add(const Duration(minutes: 46)),
    store: MemoryMealCalculatorRequestStore(),
    publishWindow: (_, _) async {},
    readContext: state.readContext,
    isMealRelevant: state.isMealRelevant,
    projectExtendedConfirmation: (_, _, _, _) async {},
    extendedCarbsSkipped: state.extendedCarbsSkipped,
    readExtendedReceipts: (_, _) async => mirror,
    readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
    linkExtendedCarbs: state.linkExtendedCarbs,
    onError: (error, _) => fail('$error'),
  );

  Map<String, dynamic> mirrorEntry() => {
    'id': 'ns-1',
    'at': entryAt.millisecondsSinceEpoch,
    'carbs': 15,
    'duration': const Duration(hours: 2).inMilliseconds,
    'valid': true,
    'observedAt': entryAt.millisecondsSinceEpoch,
  };

  test(
    'starting without eCarbs first matches an entry already synced',
    () async {
      final mirror = <Map<String, dynamic>>[];
      final calculator = mirrorController(mirror);
      await calculator.register(event(1), openedAt: opened);
      // Synced into the mirror without a live observation reaching the
      // controller, before the monitor's next poll.
      mirror.add(mirrorEntry());
      int? skipped;
      await calculator.startWithoutFirstRequestExtendedCarbs(1, (
        pending,
      ) async {
        skipped = pending;
        return true;
      });

      expect(skipped, 0);
      expect((await links()).single.requestAt, isNull);
    },
  );

  test(
    'a skipped first request is not reopened by a late instruction',
    () async {
      final mirror = <Map<String, dynamic>>[];
      final calculator = mirrorController(mirror);
      await calculator.register(event(1), openedAt: opened);
      final skippedAt = opened.add(const Duration(minutes: 50));
      await withClock(
        Clock.fixed(skippedAt),
        () => calculator.startWithoutFirstRequestExtendedCarbs(1, (
          pending,
        ) async {
          await db.mealDao.skipFirstRequestExtendedCarbs(1, pending);
          return true;
        }),
      );
      expect((await db.mealDao.getMealById(1))!.skippedExtendedCarbs, 15);

      // A late calculator command for that request.
      await calculator.register(event(1), sessionId: 'pip', openedAt: opened);
      mirror.add(mirrorEntry());
      await calculator.refresh();

      expect(await links(), isEmpty);
      expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);

      // A later skip of another request keeps the first one ended.
      await db.mealDao.writeMeal(
        1,
        MealCompanion(
          skippedExtendedCarbsRequestAt: Value(
            skippedAt.add(const Duration(hours: 1)).millisecondsSinceEpoch,
          ),
        ),
      );
      await calculator.register(event(1), sessionId: 'pip', openedAt: opened);
      expect(await links(), isEmpty);
    },
  );

  test('a summary instruction made after the skip is still matched', () async {
    final mirror = <Map<String, dynamic>>[];
    final calculator = mirrorController(mirror);
    await calculator.register(event(1), openedAt: opened);
    await withClock(
      Clock.fixed(opened.add(const Duration(minutes: 1))),
      () =>
          calculator.startWithoutFirstRequestExtendedCarbs(1, (pending) async {
            await db.mealDao.skipFirstRequestExtendedCarbs(1, pending);
            return true;
          }),
    );

    // Opened from the meal summary after the meal moved on.
    mirror.add(mirrorEntry());
    await calculator.register(
      event(1),
      sessionId: 'summary',
      openedAt: opened.add(const Duration(minutes: 2)),
    );

    expect(await calculator.hasPendingScheduledExtendedCarbs(1), isFalse);
    expect((await links()).single.requestAt, isNull);
  });
}
