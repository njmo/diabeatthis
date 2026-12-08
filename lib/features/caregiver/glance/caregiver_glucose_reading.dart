import '../../../core/domain/model/glucose.dart';

/// Minimal, read-only presentation state. Never use this for treatment or alarms.
final class CaregiverGlucoseReading {
  const CaregiverGlucoseReading._({
    required this.mgDl,
    required this.measuredAt,
    required this.direction,
    required this.history,
  });

  final int mgDl;
  final DateTime measuredAt;
  final String direction;

  /// Actual measurement timestamps, oldest first. No interpolated samples.
  final List<GlucoseGlancePoint> history;

  /// Only describe a five-minute delta if a nearby actual sample exists.
  int? get delta {
    for (final point in history.reversed) {
      final age = measuredAt.difference(point.measuredAt);
      if (age < const Duration(minutes: 4)) continue;
      if (age > const Duration(minutes: 6)) break;
      return mgDl - point.mgDl;
    }
    return null;
  }

  /// The age is based on measurement time, never on notification or fetch time.
  static const freshness = Duration(minutes: 7);
  static const clockTolerance = Duration(seconds: 30);
  static const maxValue = 2000;

  Duration ageAt(DateTime now) {
    final age = now.difference(measuredAt);
    return age.isNegative ? Duration.zero : age;
  }

  bool isFreshAt(DateTime now) =>
      !measuredAt.isAfter(now.add(clockTolerance)) && ageAt(now) < freshness;

  /// Preserve the latest accepted sample on empty/out-of-order replies.
  /// Callers must discard [previous] when account or connection scope changes.
  static CaregiverGlucoseReading? select(
    Iterable<Glucose> samples, {
    required DateTime now,
    CaregiverGlucoseReading? previous,
  }) {
    var latest = previous;
    if (latest != null && latest.measuredAt.isAfter(now.add(clockTolerance))) {
      latest = null;
    }
    final valid = <Glucose>[];
    for (final sample in samples) {
      if (sample.type != GlucoseType.cgm ||
          sample.sgv <= 0 ||
          sample.sgv > maxValue ||
          sample.date.isAfter(now.add(clockTolerance))) {
        continue;
      }
      valid.add(sample);
    }
    Glucose? newest;
    for (final sample in valid) {
      if ((latest != null && !sample.date.isAfter(latest.measuredAt)) ||
          (newest != null && !sample.date.isAfter(newest.date))) {
        continue;
      }
      newest = sample;
    }
    if (newest != null) {
      final measurementTime = newest.date.toUtc();
      final cutoff = measurementTime.subtract(const Duration(minutes: 30));
      final points = <DateTime, int>{};
      final conflicts = <DateTime>{};
      for (final sample in valid) {
        final time = sample.date.toUtc();
        if (time.isBefore(cutoff) || time.isAfter(measurementTime)) continue;
        if (points.containsKey(time) && points[time] != sample.sgv) {
          conflicts.add(time);
        }
        points.putIfAbsent(time, () => sample.sgv);
      }
      // Never pick one of two conflicting newest measurements by response order.
      if (conflicts.contains(measurementTime)) return latest;
      // Ambiguous older readings must not appear as a fabricated trend.
      for (final time in conflicts) {
        points.remove(time);
      }
      points[measurementTime] = newest.sgv;
      final ordered = points.keys.toList()..sort();
      latest = CaregiverGlucoseReading._(
        mgDl: newest.sgv,
        measuredAt: measurementTime,
        direction: _direction(newest.direction),
        history: List.unmodifiable(
          ordered
              .skip(ordered.length > 12 ? ordered.length - 12 : 0)
              .map((time) => GlucoseGlancePoint(points[time]!, time)),
        ),
      );
    }
    return latest;
  }

  /// Nightscout's created_at can describe upload rather than measurement.
  /// For glance surfaces require the explicit CGM measurement timestamp.
  static CaregiverGlucoseReading? fromNightscout(
    Iterable<Object?> entries, {
    required DateTime now,
    CaregiverGlucoseReading? previous,
  }) {
    final samples = <Glucose>[];
    for (final entry in entries) {
      if (entry is! Map) continue;
      final date = entry['date'];
      final value = entry['sgv'];
      if (entry['type'] != null && entry['type'] != 'sgv' ||
          date is! num ||
          !date.isFinite ||
          date != date.truncate() ||
          date <= 0 ||
          date > now.add(clockTolerance).millisecondsSinceEpoch ||
          value is! num ||
          !value.isFinite ||
          value != value.truncate() ||
          value <= 0 ||
          value > maxValue) {
        continue;
      }
      samples.add(
        Glucose(
          externalId: null,
          source: GlucoseSource.cloud,
          date: DateTime.fromMillisecondsSinceEpoch(date.toInt(), isUtc: true),
          sgv: value.toInt(),
          direction: entry['direction'] is String
              ? entry['direction'] as String
              : 'NONE',
        ),
      );
    }
    return select(samples, now: now, previous: previous);
  }

  static String _direction(String direction) => switch (direction) {
    'DoubleUp' ||
    'SingleUp' ||
    'FortyFiveUp' ||
    'Flat' ||
    'FortyFiveDown' ||
    'SingleDown' ||
    'DoubleDown' => direction,
    _ => 'NONE',
  };

  /// Sensitive local-only state for native presentation bridges. Never log or send in push payloads.
  Map<String, Object> toPlatformMap() => {
    'mgDl': mgDl,
    'measuredAtMs': measuredAt.millisecondsSinceEpoch,
    'direction': direction,
    'staleAtMs': measuredAt.add(freshness).millisecondsSinceEpoch,
    if (history.length > 1)
      'history': history.map((point) => point.toMap()).toList(),
    if (delta != null) 'delta': delta!,
  };
}

final class GlucoseGlancePoint {
  const GlucoseGlancePoint(this.mgDl, this.measuredAt);

  final int mgDl;
  final DateTime measuredAt;

  Map<String, int> toMap() => {
    'mgDl': mgDl,
    'measuredAtMs': measuredAt.millisecondsSinceEpoch,
  };
}
