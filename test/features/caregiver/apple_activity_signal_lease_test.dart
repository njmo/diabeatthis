import 'package:diabeatthis/features/caregiver/glance/glucose_activity_signal_lease.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Activity signal lease expires without extending duration on restore',
    () {
      const now = 1800000000000;
      const scope = 'binding|generation';
      final lease = AppleActivitySignalLease(
        scope,
        AppleActivitySession(
          'synthetic-activity',
          now + appleActivitySignalMaxMs,
        ),
      );
      final restored = AppleActivitySignalLease.parse(lease.encode())!;
      expect(restored.valid(scope, now), true);
      expect(
        restored.session.matches(
          AppleActivitySession(
            "synthetic-activity",
            now + appleActivitySignalMaxMs,
          ),
        ),
        true,
      );
      expect(
        restored.session.matches(
          AppleActivitySession(
            "other-activity",
            now + appleActivitySignalMaxMs,
          ),
        ),
        false,
      );
      expect(
        restored.session.matches(
          AppleActivitySession(
            "synthetic-activity",
            now + appleActivitySignalMaxMs + 1,
          ),
        ),
        false,
      );
      expect(restored.valid(scope, now + appleActivitySignalMaxMs - 1), true);
      expect(restored.valid(scope, now + appleActivitySignalMaxMs), false);
      expect(restored.valid(null, now), false);
      expect(restored.valid('other|generation', now), false);
      expect(restored.valid(scope, now - 1), false);
    },
  );
  test('malformed lease is rejected', () {
    expect(AppleActivitySignalLease.parse('invalid'), isNull);
    expect(AppleActivitySignalLease.parse('scope|bad'), isNull);
  });
}
