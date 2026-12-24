import '../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../../features/meal_advisor/domain/utils/extended_carbs_schedule_settings.dart';

/// eCarbs may start this much before the planned start.
const extendedCarbsEarlyStartTolerance = Duration(minutes: 5);

/// eCarbs entered after the reminder, without shifting the start, still
/// belong to the meal for this long after the planned start.
const extendedCarbsLateStartTolerance = Duration(minutes: 10);

/// The child is reminded when eCarbs are still missing this long after the
/// calculator handoff.
const extendedCarbsReminderDelay = Duration(minutes: 5);

bool extendedCarbsStartMatches(int actualAt, int expectedAt) {
  final offset = actualAt - expectedAt;
  return offset >= -extendedCarbsEarlyStartTolerance.inMilliseconds &&
      offset <= extendedCarbsLateStartTolerance.inMilliseconds;
}

/// Conservative matching: ambiguous or unsupported evidence keeps the card open.
class MealCalculatorEvidence {
  MealCalculatorEvidence({
    required this.event,
    required this.openedAt,
    this.allowPartialOrSurplus = true,
  });

  final AapsBolusSuggestionNotificationEvent event;
  final DateTime openedAt;
  final bool allowPartialOrSurplus;
  final Map<String, Map<String, dynamic>> _extended = {};
  List<Map<String, dynamic>> _submissions = const [];
  List<int> _mealWizardTimes = const [];
  List<Map<String, dynamic>> _manualExtended = const [];

  bool update(Map<String, dynamic> payload) {
    _manualExtended =
        (payload['manualExtendedCarbs'] as List?)
            ?.map((item) => Map<String, dynamic>.from(item as Map))
            .toList() ??
        const [];
    _mealWizardTimes =
        (payload['mealWizardTimes'] as List?)?.whereType<int>().toList() ??
        const [];
    _submissions = (payload['submissions'] as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .where(
          (row) =>
              row['at'] >= openedAt.millisecondsSinceEpoch &&
              row['at'] <=
                  openedAt
                      .add(const Duration(minutes: 20))
                      .millisecondsSinceEpoch &&
              row['carbs'] is num &&
              (row['carbs'] as num).isFinite &&
              (row['carbs'] as num) > 0,
        )
        .toList();
    final incoming = <Map>[
      ...?((payload['extendedCarbs'] as List?)?.cast<Map>()),
      if (payload['extendedCarb'] case final Map carb) carb,
    ];
    for (final carb in incoming) {
      final row = Map<String, dynamic>.from(carb);
      if (row['observedAt'] case final int observed) {
        if (observed < openedAt.millisecondsSinceEpoch) continue;
      }
      final id = row['id'];
      final at = row['at'];
      if (id != null) {
        // The same local record may later acquire its Nightscout ID.
        if (_isNewer(_extended['at:$at'], row)) continue;
        _extended.removeWhere(
          (_, known) => known['id'] == null && known['at'] == at,
        );
      }
      final existing = id == null
          ? _extended.entries.where((entry) => entry.value['at'] == at).toList()
          : const <MapEntry<String, Map<String, dynamic>>>[];
      final key =
          id?.toString() ??
          (existing.length == 1 ? existing.single.key : 'at:$at');
      if (id == null && existing.length == 1) {
        row['id'] = existing.single.value['id'];
      }
      if (_isNewer(_extended[key], row)) continue;
      _extended[key] = row;
    }
    // A manual link can point outside the automatic receipt window. Check its
    // current mirror version by start time, and retain explicit invalidations
    // even after they release the link.
    for (final row in _manualExtended) {
      if (row['updatedAt'] == null) continue;
      final at = row['at'];
      if (_extended.values.any(
        (known) => known['at'] == at && _isNewer(known, row),
      )) {
        continue;
      }
      _extended.removeWhere((_, known) => known['at'] == at);
      _extended[row['id']?.toString() ?? 'at:$at'] = row;
    }
    // Entries another meal or request already owns never count again.
    final claimed =
        (payload['claimedExtendedCarbs'] as List?)?.whereType<int>().toSet() ??
        const <int>{};
    bolusConfirmed = event.carbs == 0;
    scheduledExtendedCarbRows = const [];
    expectedExtendedCarbsStarts = const [];
    _scheduledDurationMs = null;
    carbsEntered = false;
    enteredCarbsTotal = 0;
    scheduledExtendedCarbsTotal = 0;
    final claimedWizards = (payload['claimedWizards'] as List?)
        ?.whereType<int>()
        .toSet();
    carbsOwnershipKnown = claimedWizards != null;
    extendedCarbsConfirmed = event.extendedCarbs <= 0;
    extendedCarbsSurplus = false;
    if (event.carbs < 0) {
      // Negative corrections are carb entries, never bolus calculator results.
      bolusConfirmed =
          _extended.values
              .where(
                (row) =>
                    row['valid'] == true &&
                    row['carbs'] == event.carbs &&
                    row['duration'] == 0 &&
                    row['at'] >= openedAt.millisecondsSinceEpoch &&
                    row['at'] <=
                        openedAt
                            .add(const Duration(minutes: 20))
                            .millisecondsSinceEpoch,
              )
              .length ==
          1;
      return bolusConfirmed && extendedCarbsConfirmed;
    }
    if (event.carbs == 0 && event.extendedCarbs <= 0) {
      return false;
    }
    final started = openedAt.millisecondsSinceEpoch;
    final deadline = openedAt
        .add(const Duration(minutes: 20))
        .millisecondsSinceEpoch;
    final matching = _submissions
        .where(
          (row) =>
              row['at'] >= started &&
              row['at'] <= deadline &&
              row['valid'] == true,
        )
        .toList();
    final enteredCarbs = matching.fold<num>(
      0,
      (sum, row) => sum + (row['carbs'] as num),
    );
    // Only for showing grams: entries owned by another meal never count, but
    // the bolus decisions above keep their own rules.
    enteredCarbsTotal = matching
        .where((row) => claimedWizards?.contains(row['at']) != true)
        .fold<num>(0, (sum, row) => sum + (row['carbs'] as num));
    final deliveredCarbs = matching
        .where((row) => row['complete'] == true)
        .fold<num>(0, (sum, row) => sum + (row['carbs'] as num));
    bool meets(num actual, num expected) => allowPartialOrSurplus
        ? actual >= expected - 0.001
        : (actual - expected).abs() <= 0.001;
    final unambiguousCalculator = allowPartialOrSurplus || matching.length == 1;
    carbsEntered =
        event.carbs > 0 &&
        unambiguousCalculator &&
        meets(enteredCarbs, event.carbs);
    bolusConfirmed =
        event.carbs == 0 ||
        (payload.containsKey('mealBolusConfirmed')
            ? payload['mealBolusConfirmed'] == true
            : unambiguousCalculator && meets(deliveredCarbs, event.carbs));
    if (event.extendedCarbs > 0 &&
        event.extendedCarbsDeliveryMode !=
            ExtendedCarbsDeliveryMode.extraBolus) {
      final delay = event.extendedCarbsDelayMinutes;
      final duration = event.extendedCarbsDurationMinutes;
      if (delay != null && duration != null) {
        final anchor =
            payload['mealWizardAt'] as int? ??
            (matching.isNotEmpty ? matching.first['at'] as int : started);
        expectedExtendedCarbsStarts =
            (_mealWizardTimes.isEmpty ? [anchor] : _mealWizardTimes)
                .map((at) => at + Duration(minutes: delay).inMilliseconds)
                .toList();
        _scheduledDurationMs = Duration(minutes: duration).inMilliseconds;
        final manualByStart = {
          for (final row in _manualExtended) row['at']: row,
        };
        final scheduledRows =
            [
                  ..._extended.values.where(
                    (row) => !manualByStart.containsKey(row['at']),
                  ),
                  for (final row in manualByStart.values)
                    _extended.values
                            .where((entry) => entry['at'] == row['at'])
                            .lastOrNull ??
                        row,
                ]
                .where(
                  (row) =>
                      row['valid'] == true &&
                      !claimed.contains(row['at']) &&
                      row['carbs'] is num &&
                      (row['carbs'] as num).isFinite &&
                      (row['carbs'] as num) > 0 &&
                      (manualByStart.containsKey(row['at'])
                          ? (row['duration'] as num) >=
                                Duration.millisecondsPerMinute
                          : row['duration'] == _scheduledDurationMs &&
                                expectedExtendedCarbsStarts.any(
                                  (expected) => extendedCarbsStartMatches(
                                    row['at'] as int,
                                    expected,
                                  ),
                                )),
                )
                .toList();
        final uniqueStarts = scheduledRows.map((row) => row['at']).toSet();
        if (uniqueStarts.length != scheduledRows.length) return false;
        scheduledExtendedCarbRows = List.unmodifiable(scheduledRows);
        final scheduledCarbs = scheduledRows.fold<num>(
          0,
          (sum, row) => sum + (row['carbs'] as num),
        );
        scheduledExtendedCarbsTotal = scheduledCarbs;
        extendedCarbsConfirmed = meets(scheduledCarbs, event.extendedCarbs);
        extendedCarbsSurplus = scheduledCarbs > event.extendedCarbs + 0.001;
      }
    }
    return bolusConfirmed && extendedCarbsConfirmed;
  }

  bool bolusConfirmed = false;
  bool carbsEntered = false;
  bool extendedCarbsConfirmed = false;

  /// Calculator carbs and scheduled eCarbs this request's evidence shows,
  /// even when they fall short of the request.
  num enteredCarbsTotal = 0;
  num scheduledExtendedCarbsTotal = 0;

  /// Whether [enteredCarbsTotal] already excludes entries of other meals.
  bool carbsOwnershipKnown = false;
  bool extendedCarbsSurplus = false;

  /// The unambiguous eCarbs entries matching the schedule, even when they do
  /// not yet add up to the request. They become the meal's durable links.
  List<Map<String, dynamic>> scheduledExtendedCarbRows = const [];

  int? _scheduledDurationMs;

  /// Start times of entries AAPS reported as no longer valid, or as edited to
  /// a duration other than the schedule's. Manually linked entries keep
  /// their actual duration for as long as they remain valid eCarbs.
  Set<int> get invalidatedExtendedCarbs => {
    for (final row in _extended.values)
      if (row['at'] is int && _invalidated(row)) row['at'] as int,
  };

  bool _invalidated(Map<String, dynamic> row) {
    if (row['valid'] == false) return true;
    final duration = row['duration'];
    if (duration is! int) return false;
    return _manualExtended.any((entry) => entry['at'] == row['at'])
        ? duration < Duration.millisecondsPerMinute ||
              (row['carbs'] as num) <= 0
        : _scheduledDurationMs != null && duration != _scheduledDurationMs;
  }

  bool _isNewer(Map<String, dynamic>? current, Map<String, dynamic> incoming) {
    final currentAt = current?['updatedAt'] as int?;
    final incomingAt = incoming['updatedAt'] as int?;
    return currentAt != null && (incomingAt == null || currentAt > incomingAt);
  }

  /// When the planned eCarbs should start, once a schedule is known.
  List<int> expectedExtendedCarbsStarts = const [];

  int? get expectedExtendedCarbsStartAt =>
      expectedExtendedCarbsStarts.firstOrNull;

  Map<String, dynamic> get evidence => {
    'submissions': _submissions,
    'extendedCarbs': _extended.values.toList(),
    if (_manualExtended.isNotEmpty) 'manualExtendedCarbs': _manualExtended,
    if (_mealWizardTimes.isNotEmpty) 'mealWizardTimes': _mealWizardTimes,
  };
}
