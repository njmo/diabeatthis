import 'package:diabeatthis/common/meal/calculator/meal_calculator_evidence.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_controller.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_request_store.dart';
import 'package:diabeatthis/common/meal/calculator/meal_calculator_state_use_case.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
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

  MealCalculatorRequestController controller() =>
      MealCalculatorRequestController(
        now: () => wizardAt.add(const Duration(minutes: 46)),
        store: MemoryMealCalculatorRequestStore(),
        publishWindow: (_, _) async {},
        readContext: state.readContext,
        isMealRelevant: state.isMealRelevant,
        projectExtendedConfirmation: (_, _, _, _) async =>
            fail('the link transaction owns the confirmation'),
        readClaimedExtendedCarbs: state.readClaimedExtendedCarbs,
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
      expect(await state.extendedCarbsSkipped(1, later), isFalse);
      expect(await state.extendedCarbsSkipped(1, opened), isTrue);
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
}
