import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/features/caregiver/glance/glucose_signal_throttle.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1);
  Glucose sample(DateTime at, {GlucoseType type = GlucoseType.cgm}) => Glucose(
    externalId: null,
    source: GlucoseSource.cloud,
    date: at,
    sgv: 126,
    direction: 'Flat',
    type: type,
  );

  test(
    'one signal per fresh five-minute sample, not duplicates or overlapping writes',
    () {
      final gate = GlucoseSignalThrottle();
      expect(gate.begin(sample(now), now), true);
      expect(gate.begin(sample(now), now), false);
      gate.finish(now, sent: true, attemptedAt: now);
      final next = now.add(const Duration(minutes: 5));
      expect(gate.begin(sample(now), next), false);
      expect(gate.begin(sample(next), next), true);
      gate.finish(next, sent: true);
    },
  );

  test(
    'only actual write attempts start cooldown, measured after completion',
    () {
      final gate = GlucoseSignalThrottle();
      expect(gate.begin(sample(now), now), true);
      gate.finish(now, sent: false);
      expect(gate.begin(sample(now), now), true);
      gate.finish(
        now,
        sent: true,
        attemptedAt: now.add(const Duration(seconds: 3)),
      );
      final early = now.add(const Duration(seconds: 252));
      expect(gate.begin(sample(early), early), false);
      final next = now.add(const Duration(seconds: 253));
      expect(gate.begin(sample(next), next), true);
    },
  );

  test('shorter cadence, old or non-CGM events do not cause signal spam', () {
    final gate = GlucoseSignalThrottle();
    expect(gate.begin(sample(now, type: GlucoseType.manual), now), false);
    expect(
      gate.begin(sample(now.subtract(const Duration(minutes: 8))), now),
      false,
    );
    expect(gate.begin(sample(now), now), true);
    gate.finish(now, sent: false, attemptedAt: now);
    final minute = now.add(const Duration(minutes: 1));
    expect(gate.begin(sample(minute), minute), false);
    final next = now.add(const Duration(minutes: 5));
    expect(gate.begin(sample(next), next), true);
    gate.finish(next, sent: true);
  });
}
