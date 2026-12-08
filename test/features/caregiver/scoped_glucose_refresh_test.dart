import 'dart:async';

import 'package:diabeatthis/features/caregiver/glance/caregiver_glucose_reading.dart';
import 'package:diabeatthis/features/caregiver/glance/scoped_glucose_refresh.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1);
  final reading = CaregiverGlucoseReading.fromNightscout([
    {'date': now.millisecondsSinceEpoch, 'sgv': 126},
  ], now: now)!;

  test('no network access when initial consent denied', () async {
    var cleared = false;
    await runScopedGlucoseRefresh(
      authorized: () async => false,
      stillLocal: () async => true,
      fetch: () async => fail('must not fetch'),
      publish: (_) async => fail('must not publish'),
      clear: () async {
        cleared = true;
      },
    );
    expect(cleared, true);
  });

  test(
    'revocation while fetch is pending clears and never publishes',
    () async {
      final fetched = Completer<CaregiverGlucoseReading?>();
      final started = Completer<void>();
      var allowed = true;
      var cleared = false;
      final run = runScopedGlucoseRefresh(
        authorized: () async => allowed,
        stillLocal: () async => true,
        fetch: () {
          started.complete();
          return fetched.future;
        },
        publish: (_) async => fail('revoked'),
        clear: () async {
          cleared = true;
        },
      );
      await started.future;
      allowed = false;
      fetched.complete(reading);
      await run;
      expect(cleared, true);
    },
  );

  test('one delayed retry after an unchanged reading, no more', () async {
    var fetches = 0, writes = 0, waits = 0;
    await runScopedGlucoseRefresh(
      authorized: () async => true,
      stillLocal: () async => true,
      fetch: () async {
        fetches++;
        return reading;
      },
      publish: (_) async {
        writes++;
        return false;
      },
      retryDelay: () async {
        waits++;
      },
      clear: () async => fail('not revoked'),
    );
    expect([fetches, writes, waits], [2, 2, 1]);
  });

  test('retry is canceled by revocation', () async {
    var allowed = true, fetches = 0, cleared = false;
    await runScopedGlucoseRefresh(
      authorized: () async => allowed,
      stillLocal: () async => true,
      fetch: () async {
        fetches++;
        return reading;
      },
      publish: (_) async => false,
      retryDelay: () async {
        allowed = false;
      },
      clear: () async {
        cleared = true;
      },
    );
    expect(fetches, 1);
    expect(cleared, true);
  });

  test('local generation changes while second admission in flight', () async {
    final second = Completer<bool>();
    final secondStarted = Completer<void>();
    var count = 0;
    var local = true;
    var cleared = false;
    final run = runScopedGlucoseRefresh(
      authorized: () async {
        if (++count == 1) return true;
        secondStarted.complete();
        return second.future;
      },
      stillLocal: () async => local,
      fetch: () async => reading,
      publish: (_) async => fail('old generation'),
      clear: () async {
        cleared = true;
      },
    );
    await secondStarted.future;
    local = false;
    second.complete(true);
    await run;
    expect(cleared, true);
  });
}
