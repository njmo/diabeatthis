import 'package:diabeatthis/features/caregiver/glance/apple_watch_provision.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const now = 1800000000000;
  const nonce = 'aabbccdd-1234-5678-90ab-1234567890ab';
  test('durable handshake receipt binds nonce and deadline', () {
    final pending = AppleWatchProvision.start(nonce.toUpperCase(), now)!;
    final restored = AppleWatchProvision.parse(pending.encode())!;
    expect(restored.matches(nonce, now + 59999), isTrue);
    expect(restored.matches(nonce, now + 60000), isFalse);
    expect(restored.matches(nonce, now - 1), isFalse);
    expect(restored.matches('b$nonce', now), isFalse);
  });
  test('malformed persisted receipt fails closed', () {
    expect(AppleWatchProvision.parse('secret|123'), isNull);
    expect(AppleWatchProvision.parse('$nonce|not-a-date'), isNull);
    expect(AppleWatchProvision.start('invalid', now), isNull);
    expect(AppleWatchProvision.parse('$nonce|0')!.validAt(now), isFalse);
  });
}
