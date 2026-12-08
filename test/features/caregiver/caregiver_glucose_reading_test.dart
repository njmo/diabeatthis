import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/features/caregiver/glance/caregiver_glucose_reading.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1, 12);
  Glucose sample(
    int age, {
    int value = 126,
    GlucoseType type = GlucoseType.cgm,
    String direction = 'Flat',
  }) => Glucose(
    externalId: null,
    source: GlucoseSource.cloud,
    date: now.subtract(Duration(minutes: age)),
    sgv: value,
    direction: direction,
    type: type,
  );

  test('only valid source-time CGM samples, ordered by measurement', () {
    final result = CaregiverGlucoseReading.select([
      sample(4),
      sample(1, type: GlucoseType.manual),
      sample(-1),
      sample(2, value: 0),
      sample(3, value: 127),
      sample(6),
    ], now: now)!;
    expect(result.mgDl, 127);
    expect(result.measuredAt, now.subtract(const Duration(minutes: 3)));
  });

  test('duplicate or delayed fetch never changes freshness or value', () {
    final first = CaregiverGlucoseReading.select([sample(2)], now: now)!;
    final later = now.add(const Duration(minutes: 5));
    expect(
      CaregiverGlucoseReading.select(
        [sample(2, value: 140), sample(3)],
        now: later,
        previous: first,
      ),
      same(first),
    );
    expect(first.isFreshAt(now), isTrue);
    expect(first.isFreshAt(later), isFalse);
    expect(first.ageAt(later), const Duration(minutes: 7));
    expect(
      CaregiverGlucoseReading.select([], now: later, previous: first),
      same(first),
    );
  });

  test('Nightscout upload timestamp cannot masquerade as measurement', () {
    final old = now.subtract(const Duration(minutes: 12));
    final result = CaregiverGlucoseReading.fromNightscout([
      {'sgv': 143, 'created_at': now.toIso8601String()},
      {
        'sgv': 122,
        'date': old.millisecondsSinceEpoch,
        'created_at': now.toIso8601String(),
      },
      {'type': 'mbg', 'sgv': 144, 'date': now.millisecondsSinceEpoch},
      {
        'sgv': 146,
        'date': now.add(const Duration(seconds: 31)).millisecondsSinceEpoch,
      },
    ], now: now)!;
    expect(result.mgDl, 122);
    expect(result.measuredAt, old);
    expect(result.isFreshAt(now), isFalse);
  });

  test(
    'small future clock skew is tolerated but large skew and invalid values are rejected',
    () {
      final result = CaregiverGlucoseReading.fromNightscout([
        {
          'date': now.add(const Duration(seconds: 15)).millisecondsSinceEpoch,
          'sgv': 126,
        },
        {
          'date': now.add(const Duration(seconds: 31)).millisecondsSinceEpoch,
          'sgv': 130,
        },
        {
          'date': now.add(const Duration(seconds: 20)).millisecondsSinceEpoch,
          'sgv': 1e20,
        },
      ], now: now)!;
      expect(result.mgDl, 126);
      expect(result.ageAt(now), Duration.zero);
      expect(result.isFreshAt(now), true);
    },
  );

  test('native bridge contains no identifiers and sanitizes unknown trend', () {
    final result = CaregiverGlucoseReading.select([
      sample(0, direction: 'unexpected'),
    ], now: now)!;
    expect(result.toPlatformMap(), {
      'mgDl': 126,
      'measuredAtMs': now.millisecondsSinceEpoch,
      'direction': 'NONE',
      'staleAtMs': now.add(const Duration(minutes: 7)).millisecondsSinceEpoch,
    });
  });
  test(
    'history is real, chronological, bounded and delta uses actual samples',
    () {
      final reading = CaregiverGlucoseReading.select([
        sample(5, value: 120),
        sample(31, value: 111),
        sample(0, value: 124),
        sample(10, value: 117),
        sample(15, value: 110),
        sample(15, value: 112),
        sample(2, type: GlucoseType.manual),
      ], now: now)!;
      expect(reading.history.map((point) => point.mgDl), [117, 120, 124]);
      expect(reading.delta, 4);
      expect(reading.toPlatformMap()['delta'], 4);
      expect(reading.toPlatformMap()['history'], hasLength(3));
    },
  );

  test('missing five-minute sample never invents a delta', () {
    final reading = CaregiverGlucoseReading.select([
      sample(0),
      sample(2, value: 120),
      sample(10, value: 111),
    ], now: now)!;
    expect(reading.delta, isNull);
    expect(reading.toPlatformMap().containsKey('delta'), isFalse);
  });
  test('conflicting latest readings do not replace the previous sample', () {
    final previous = CaregiverGlucoseReading.select([sample(5)], now: now)!;
    final ambiguous = [sample(0, value: 130), sample(0, value: 150)];
    expect(CaregiverGlucoseReading.select(ambiguous, now: now), isNull);
    expect(
      CaregiverGlucoseReading.select(
        ambiguous.reversed,
        now: now,
        previous: previous,
      ),
      same(previous),
    );
  });

  test('at most 12 points are sent to presentation surfaces', () {
    final reading = CaregiverGlucoseReading.select(
      List.generate(31, (age) => sample(age)),
      now: now,
    )!;
    expect(reading.history, hasLength(12));
    expect(reading.history.last.measuredAt, now);
  });
}
