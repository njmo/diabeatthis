import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show mapEquals, setEquals;

import '../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../meal_add_on_bolus_context.dart';
import '../meal_next_step.dart';
import 'meal_calculator_entries_provider.dart';
import 'meal_calculator_evidence.dart';
import 'meal_calculator_request.dart';
import 'meal_calculator_request_store.dart';

/// The foreground service is the only owner. Views receive projections of this state.
class MealCalculatorRequestController {
  MealCalculatorRequestController({
    required this.store,
    required this.publishWindow,
    required this.readContext,
    required this.projectExtendedConfirmation,
    required this.onError,
    this.isMealRelevant,
    this.closeWindow,
    this.onComplete,
    this.onEntriesChanged,
    this.onTreatmentSurplus,
    this.readAcceptedWizards,
    this.readExtendedReceipts,
    this.remindExtendedCarbs,
    this.readClaimedWizards,
    this.readClaimedExtendedCarbs,
    this.readManualExtendedCarbs,
    this.extendedCarbsSkipped,
    this.linkExtendedCarbs,
    DateTime Function()? now,
  }) : _now = now ?? clock.now;

  final DateTime Function() _now;
  final MealCalculatorRequestStore store;
  final Future<void> Function(String, List<bool>) publishWindow;
  final Future<MealAddOnBolusContext?> Function(int) readContext;
  final Future<void> Function(int, DateTime, int, bool)
  projectExtendedConfirmation;
  final void Function(Object, StackTrace) onError;
  final Future<bool> Function(int)? isMealRelevant;

  /// Whether the meal's request at the given time (null: one without a saved
  /// context, opened at the second time) ended without its pending eCarbs.
  final Future<bool> Function(int, DateTime?, DateTime)? extendedCarbsSkipped;
  final Future<void> Function(String)? closeWindow;
  final Future<void> Function(int)? onComplete;
  final void Function()? onEntriesChanged;
  Set<int> _savedEntries = const {};
  Map<int, MealFirstRequestAmounts> _savedAmounts = const {};
  String _savedExtendedCarbEvidence = '[]';
  final Future<void> Function(int)? onTreatmentSurplus;
  final Future<List<int>?> Function(int, DateTime, int)? readAcceptedWizards;
  final Future<List<Map<String, dynamic>>> Function(DateTime, DateTime)?
  readExtendedReceipts;

  /// Shows one reminder when planned eCarbs are still missing a while after
  /// the calculator handoff. The expected start is null without a schedule.
  final Future<void> Function(
    MealCalculatorRequest request,
    DateTime? expectedStart,
  )?
  remindExtendedCarbs;

  /// Creation times of calculator entries linked to another meal; they never
  /// count toward the grams the card shows for this one.
  final Future<Set<int>> Function(int mealId)? readClaimedWizards;

  /// Start times of eCarbs entries owned by another meal or another request
  /// of this meal. A null request is the meal's first calculator request.
  final Future<Set<int>> Function(int mealId, DateTime? requestAt)?
  readClaimedExtendedCarbs;

  final Future<List<Map<String, dynamic>>> Function(int, DateTime?)?
  readManualExtendedCarbs;

  /// Persists the entries matched for this request together with the
  /// confirmation, replacing [projectExtendedConfirmation]. Returns false when
  /// an entry already belongs elsewhere; the request then stays unconfirmed.
  final Future<bool> Function(
    int mealId,
    DateTime? requestAt,
    int grams,
    bool confirmed,
    List<Map<String, dynamic>> rows,
    Set<int> invalidated,
  )?
  linkExtendedCarbs;
  final Map<int, int> _firstObservedAt = {};
  final Map<String, MealCalculatorRequest> _requests = {};
  Map<String, dynamic>? _latest;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
  }

  Future<void> _queue = Future.value();
  bool _loaded = false;

  Future<void> _enqueue(Future<void> Function() operation) {
    if (_disposed) return Future.value();
    final result = _queue.then((_) async {
      if (_disposed) return;
      if (!_loaded) {
        _loaded = true;
        try {
          for (final row in await store.read()) {
            final request = MealCalculatorRequest.fromJson(row);
            _requests[_key(request.event, request.sessionId)] = request;
            for (final row
                in request.tracker.evidence['extendedCarbs'] as List) {
              if (row['observedAt'] case final int observed) {
                _firstObservedAt[row['at'] as int] = observed;
              }
            }
          }
        } catch (error, stack) {
          onError(error, stack);
        }
      }
      await operation();
    });
    _queue = result.catchError((Object error, StackTrace stack) {
      onError(error, stack);
    });
    return _queue;
  }

  String _key(AapsBolusSuggestionNotificationEvent event, String? id) =>
      event.mealId == null ? 'session:$id' : 'meal:${event.mealId}';

  Future<void> register(
    AapsBolusSuggestionNotificationEvent event, {
    String? sessionId,
    DateTime? openedAt,
    bool refreshRequirements = false,
    bool matchContext = false,
    DateTime? expectedRequestAt,
  }) => _enqueue(() async {
    final context = event.mealId == null
        ? null
        : await readContext(event.mealId!);
    // Checked here, in the queue: an instruction built for an earlier state of
    // the meal's request must not restore requirements met meanwhile, replace
    // a different request, or reopen one that ended.
    if (expectedRequestAt != null &&
        context?.requestedAt != expectedRequestAt) {
      return;
    }
    // A calculator opened before the meal's current request began, with an
    // instruction naming no request, was opened for an earlier one.
    if (expectedRequestAt == null &&
        sessionId != null &&
        openedAt != null &&
        context != null &&
        openedAt.isBefore(context.requestedAt)) {
      return;
    }
    if (matchContext &&
        context != null &&
        (event.carbs != context.requestedCarbs ||
            event.extendedCarbs !=
                (context.extendedCarbsConfirmed
                    ? 0
                    : context.requestedExtendedCarbs))) {
      return;
    }
    final key = _key(event, sessionId);
    final existing = _requests[key];
    final sameLogicalRequest =
        existing != null &&
        (context == null || existing.contextRequestedAt == context.requestedAt);
    final sameMealRequest =
        existing != null &&
        sameLogicalRequest &&
        event.carbs >= 0 &&
        existing.event.carbs == event.carbs &&
        existing.event.extendedCarbs == event.extendedCarbs &&
        existing.event.extendedCarbsDelayMinutes ==
            event.extendedCarbsDelayMinutes &&
        existing.event.extendedCarbsDurationMinutes ==
            event.extendedCarbsDurationMinutes;
    if (sessionId == null &&
        existing?.sessionId != null &&
        sameLogicalRequest &&
        !refreshRequirements) {
      await _evaluate(existing);
      await _save();
      return;
    }
    final previousSession = existing?.sessionId;
    if (previousSession != null && !sameLogicalRequest) {
      await closeWindow?.call(previousSession);
    }
    // The monitor can find an earlier main-meal entry after PiP has opened.
    // Add-ons keep their own boundary so they cannot reuse the main meal entry.
    final keepExistingStart =
        sameMealRequest &&
        !(refreshRequirements &&
            context == null &&
            openedAt != null &&
            openedAt.isBefore(existing.openedAt));
    final request = MealCalculatorRequest(
      event: event,
      sessionId: sessionId ?? (sameLogicalRequest ? previousSession : null),
      openedAt: keepExistingStart
          ? existing.openedAt
          : context?.requestedAt ?? openedAt ?? _now(),
      contextRequestedAt:
          context?.requestedAt ??
          (sameMealRequest ? existing.contextRequestedAt : null),
      evidence: sameMealRequest || (context != null && sameLogicalRequest)
          ? existing.tracker.evidence
          : null,
    );
    // One reminder per meal request, also across requirement refreshes.
    request.extendedCarbsReminderShown =
        sameMealRequest && existing.extendedCarbsReminderShown;
    _requests[key] = request;
    while (_requests.length > 20) {
      _requests.remove(_requests.keys.first);
    }
    await _evaluate(request);
    await _save();
  });

  Future<void> observe(Map<String, dynamic> evidence) => _enqueue(() async {
    _latest = Map<String, dynamic>.from(evidence);
    if (evidence['extendedCarb'] case final Map carb) {
      final row = Map<String, dynamic>.from(carb);
      final at = row['at'] as int;
      final observedAt = _now().millisecondsSinceEpoch;
      row['observedAt'] = _firstObservedAt.putIfAbsent(at, () => observedAt);
      row['updatedAt'] = observedAt;
      _latest!['extendedCarb'] = row;
      while (_firstObservedAt.length > 4096) {
        _firstObservedAt.remove(_firstObservedAt.keys.first);
      }
    }
    final hadRequests = _requests.isNotEmpty;
    for (final request in _requests.values.toList()) {
      await _evaluate(request);
    }
    if (hadRequests) await _save();
  });

  Future<void> refresh() => _enqueue(() async {
    final hadRequests = _requests.isNotEmpty;
    for (final request in _requests.values.toList()) {
      await _evaluate(request);
    }
    if (hadRequests) await _save();
  });

  Future<void> dismissAfterManualContinuation(int mealId) =>
      _enqueue(() => _dismissAfterManualContinuation(mealId));

  Future<void> _dismissAfterManualContinuation(int mealId) async {
    final key = 'meal:$mealId';
    final request = _requests[key];
    if (request == null || request.event.mealId != mealId) return;
    if (!request.matchesMealStage(mealId, null)) {
      // A later stage closes only once its context is gone, as after
      // finishing without eCarbs; a newer pending stage stays open.
      final context = await readContext(mealId);
      if (request.contextRequestedAt == null ||
          (context != null &&
              (context.requestedAt != request.contextRequestedAt ||
                  context.requestedExtendedCarbs > 0))) {
        return;
      }
    }
    _requests.remove(key);
    try {
      if (request.sessionId case final session?) {
        await closeWindow?.call(session);
      }
    } finally {
      await _save();
    }
    await onComplete?.call(mealId);
  }

  /// Starts eating without the eCarbs of the meal's first (pre-meal) request.
  /// [start] receives the grams that request still waits for (0 when there is
  /// none or they were confirmed) and runs inside the request queue, so no
  /// entry is matched to the request between reading them and closing it.
  Future<bool> startWithoutFirstRequestExtendedCarbs(
    int mealId,
    Future<bool> Function(int pendingGrams) start,
  ) async {
    var started = false;
    await _enqueue(() async {
      // Entries already in the mirror are matched first, or they would count
      // as skipped although they were entered.
      if (_requests['meal:$mealId'] case final request?) {
        await _evaluate(request);
      }
      final request = _requests['meal:$mealId'];
      final pending =
          request == null ||
              !request.matchesMealStage(mealId, null) ||
              request.tracker.extendedCarbsConfirmed
          ? 0
          : request.event.extendedCarbs;
      started = await start(pending);
      if (!started) return;
      try {
        // The meal moved on, so the eCarbs card must not keep waiting for it.
        await _dismissAfterManualContinuation(mealId);
      } catch (error, stackTrace) {
        onError(error, stackTrace);
      }
    });
    return started;
  }

  Future<bool> hasPendingScheduledExtendedCarbs(int mealId) async {
    var pending = false;
    await _enqueue(() async {
      final request = _requests['meal:$mealId'];
      if (request == null) return;
      if (request.event.extendedCarbs <= 0) return;
      await _evaluate(request);
      pending =
          _requests.containsKey('meal:$mealId') &&
          request.hasPendingScheduledExtendedCarbs;
      if (pending &&
          !request.extendedCarbsReminderShown &&
          remindExtendedCarbs != null &&
          !_now().isBefore(request.openedAt.add(extendedCarbsReminderDelay))) {
        // Marked first so a failing notification cannot repeat every poll.
        request.extendedCarbsReminderShown = true;
        final expected = request.tracker.expectedExtendedCarbsStartAt;
        try {
          await remindExtendedCarbs!(
            request,
            expected == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(expected),
          );
        } catch (error, stack) {
          onError(error, stack);
        }
      }
      await _save();
    });
    return pending;
  }

  Future<int?> requiredMealCarbs(int mealId) async {
    int? carbs;
    await _enqueue(() async {
      final request = _requests['meal:$mealId'];
      if (request?.matchesMealStage(mealId, null) == true &&
          request!.event.carbs > 0) {
        carbs = request.event.carbs;
      }
    });
    return carbs;
  }

  Future<void> _evaluate(MealCalculatorRequest request) async {
    if (_disposed) return;
    final id = request.event.mealId;
    if (id != null && isMealRelevant != null && !await isMealRelevant!(id)) {
      _requests.remove(_key(request.event, request.sessionId));
      if (request.sessionId case final session?) {
        await closeWindow?.call(session);
      }
      return;
    }
    final context = id == null ? null : await readContext(id);
    if (_disposed) return;
    // A stage finished without its eCarbs has ended; it must not claim
    // entries made afterwards. Plain summarization keeps it open.
    if (id != null &&
        extendedCarbsSkipped != null &&
        await extendedCarbsSkipped!(
          id,
          request.contextRequestedAt,
          request.openedAt,
        )) {
      _requests.remove(_key(request.event, request.sessionId));
      if (request.sessionId case final session?) {
        await closeWindow?.call(session);
      }
      return;
    }
    // A stale confirmation must not mutate a newer request for the same meal.
    if (context != null && context.requestedAt != request.contextRequestedAt) {
      return;
    }
    final evidence = <String, dynamic>{
      ...request.tracker.evidence,
      ...?_latest,
      // Restore retained extended entries before applying the new delta.
      'extendedCarbs': request.tracker.evidence['extendedCarbs'],
    };
    if (context != null && context.requestedAt == request.contextRequestedAt) {
      request.acceptedByMeal =
          !context.awaitingBolus &&
          (context.bolusConfirmed || request.event.carbs == 0);
      request.acceptedWizardTimes =
          context.acceptedWizardKeys
              .where((key) => key.startsWith('at:'))
              .map((key) => int.tryParse(key.substring(3)))
              .whereType<int>()
              .where(
                (at) =>
                    at ~/ 1000 >=
                    request.openedAt.millisecondsSinceEpoch ~/ 1000,
              )
              .toList()
            ..sort();
      evidence['mealBolusConfirmed'] = request.acceptedByMeal;
    } else if (context == null &&
        request.contextRequestedAt != null &&
        id != null) {
      final accepted = await readAcceptedWizards?.call(
        id,
        request.openedAt,
        request.event.carbs,
      );
      if (accepted != null) {
        request.acceptedByMeal = accepted.isNotEmpty;
        request.acceptedWizardTimes = accepted;
      }
      final submissions = (evidence['submissions'] as List).cast<Map>();
      evidence['mealBolusConfirmed'] =
          request.acceptedByMeal &&
          !request.acceptedWizardTimes.any(
            (at) => submissions.any(
              (row) =>
                  row['at'] == at &&
                  (row['valid'] != true || row['complete'] != true),
            ),
          );
    }
    if (request.acceptedWizardTimes.isNotEmpty) {
      evidence['mealWizardAt'] = request.acceptedWizardTimes.last;
      evidence['mealWizardTimes'] = request.acceptedWizardTimes;
    }
    if (request.event.carbs < 0 && readExtendedReceipts != null) {
      final receipts = await readExtendedReceipts!(
        request.openedAt,
        request.openedAt.add(const Duration(minutes: 20)),
      );
      evidence['extendedCarbs'] = [
        ...receipts,
        ...request.tracker.evidence['extendedCarbs'] as List,
      ];
    }
    if (id != null &&
        request.event.extendedCarbs > 0 &&
        readClaimedExtendedCarbs != null) {
      try {
        evidence['claimedExtendedCarbs'] = (await readClaimedExtendedCarbs!(
          id,
          request.contextRequestedAt,
        )).toList();
      } catch (error, stack) {
        // The link transaction still refuses an entry owned elsewhere.
        onError(error, stack);
      }
    }
    if (id != null && readClaimedWizards != null) {
      try {
        evidence['claimedWizards'] = (await readClaimedWizards!(id)).toList();
      } catch (error, stack) {
        // Without it the card does not trust the calculator carbs.
        onError(error, stack);
      }
    }
    if (id != null &&
        request.event.extendedCarbs > 0 &&
        readManualExtendedCarbs != null) {
      evidence['manualExtendedCarbs'] = await readManualExtendedCarbs!(
        id,
        request.contextRequestedAt,
      );
    }
    var complete = request.tracker.update(evidence);
    final starts = request.tracker.expectedExtendedCarbsStarts;
    if (starts.isNotEmpty && readExtendedReceipts != null) {
      // Use the same calculator anchors for the mirror read and the match.
      final ordered = starts.toList()..sort();
      final receipts = await readExtendedReceipts!(
        DateTime.fromMillisecondsSinceEpoch(
          ordered.first,
        ).subtract(extendedCarbsEarlyStartTolerance),
        DateTime.fromMillisecondsSinceEpoch(
          ordered.last,
        ).add(extendedCarbsLateStartTolerance),
      );
      if (receipts.isNotEmpty) {
        complete = request.tracker.update({
          ...evidence,
          'extendedCarbs': [
            ...receipts,
            // Retained live updates override stale mirror rows.
            ...request.tracker.evidence['extendedCarbs'] as List,
          ],
        });
      }
    }
    var extendedCarbsCounted = true;
    if (id != null &&
        request.event.extendedCarbs > 0 &&
        linkExtendedCarbs != null) {
      var linked = false;
      try {
        linked = await linkExtendedCarbs!(
          id,
          request.contextRequestedAt,
          request.event.extendedCarbs,
          request.tracker.extendedCarbsConfirmed,
          request.tracker.scheduledExtendedCarbRows,
          request.tracker.invalidatedExtendedCarbs,
        );
      } catch (error, stack) {
        // Without a durable link the eCarbs are not counted as given.
        onError(error, stack);
        if (request.contextRequestedAt case final requestedAt?) {
          try {
            await projectExtendedConfirmation(
              id,
              requestedAt,
              request.event.extendedCarbs,
              false,
            );
          } catch (error, stack) {
            onError(error, stack);
          }
        }
      }
      if (!linked) {
        // Entries that could not be linked count neither as given nor as
        // given in excess.
        extendedCarbsCounted = false;
        request.tracker.extendedCarbsSurplus = false;
        if (request.tracker.extendedCarbsConfirmed) {
          request.tracker.extendedCarbsConfirmed = false;
          complete = false;
        }
      }
    }
    request.shownInAaps = (
      // Down, so a missing fraction stays a missing gram, within the tracker's
      // tolerance. Without a known owner the card only asks whether anything
      // was entered, so an entry below one gram is raised to it.
      carbs: switch (_wholeGrams(request.tracker.enteredCarbsTotal)) {
        0
            when !request.tracker.carbsOwnershipKnown &&
                request.tracker.enteredCarbsTotal > 0 =>
          1,
        final grams => grams,
      },
      extendedCarbs: extendedCarbsCounted
          ? _wholeGrams(request.tracker.scheduledExtendedCarbsTotal)
          : 0,
      carbsOwnershipKnown: request.tracker.carbsOwnershipKnown,
    );
    if (id != null && request.tracker.extendedCarbsSurplus) {
      try {
        await onTreatmentSurplus?.call(id);
      } catch (error, stack) {
        onError(error, stack);
      }
    }
    if (!complete) request.instructionNotificationCleared = false;
    if (id != null &&
        context != null &&
        request.contextRequestedAt != null &&
        request.event.extendedCarbs > 0 &&
        linkExtendedCarbs == null) {
      await projectExtendedConfirmation(
        id,
        request.contextRequestedAt!,
        request.event.extendedCarbs,
        request.tracker.extendedCarbsConfirmed,
      );
    }
    if (complete && id != null && !request.instructionNotificationCleared) {
      try {
        await onComplete?.call(id);
        request.instructionNotificationCleared = true;
      } catch (error, stack) {
        // Notification cleanup is an observer, not a gate for the visible state.
        onError(error, stack);
      }
    }
    if (_disposed) return;
    if (request.sessionId case final session?) {
      await publishWindow(session, request.completedRows);
    }
  }

  Future<void> _save() async {
    if (_disposed) return;
    await store.write(
      _requests.values.map((request) => request.toJson()).toList(),
    );
    final entries = recordedMealCalculatorEntries(_requests.values);
    // The card also shows each first request's grams, so any change to them
    // refreshes it, not only a change in which meals have an entry.
    final amounts = mealFirstRequestAmounts(_requests.values);
    final extendedCarbEvidence = jsonEncode([
      for (final request in _requests.values)
        if (request.event.mealId != null &&
            request.hasPendingScheduledExtendedCarbs)
          [
            request.event.mealId,
            request.openedAt.millisecondsSinceEpoch,
            request.event.extendedCarbs,
            request.event.extendedCarbsDurationMinutes,
            request.shownInAaps?.extendedCarbs,
            request.tracker.expectedExtendedCarbsStarts,
            request.tracker.evidence['extendedCarbs'],
          ],
    ]);
    if (!_disposed &&
        (!setEquals(entries, _savedEntries) ||
            !mapEquals(amounts, _savedAmounts) ||
            extendedCarbEvidence != _savedExtendedCarbEvidence)) {
      _savedEntries = entries;
      _savedAmounts = amounts;
      _savedExtendedCarbEvidence = extendedCarbEvidence;
      onEntriesChanged?.call();
    }
  }
}

/// Whole grams of an entered total, read with the tracker's tolerance.
int _wholeGrams(num total) => (total + 0.001).floor();
