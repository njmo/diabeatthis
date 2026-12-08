import 'dart:convert';

import 'package:diabeatthis/features/caregiver/glance/caregiver_glucose_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1, 12);

  test('HTTPS read-only query accepts verified measurement time', () async {
    final fetcher = CaregiverGlucoseFetcher(
      () => MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/ns/api/v1/entries.json');
        expect(request.url.queryParameters, {
          'count': '12',
          'find[type]': 'sgv',
          'token': 'synthetic',
        });
        expect(request.followRedirects, isFalse);
        return http.Response(
          jsonEncode([
            {'type': 'sgv', 'sgv': 126, 'date': now.millisecondsSinceEpoch},
          ]),
          200,
        );
      }),
    );
    final reading = await fetcher.fetch(
      url: 'https://example.invalid/ns/',
      token: 'synthetic',
      now: () => now,
    );
    expect(reading?.mgDl, 126);
    expect(reading?.measuredAt, now);
  });

  test('rejects insecure or unexpected URL without network requests', () async {
    final fetcher = CaregiverGlucoseFetcher(
      () => MockClient((_) async {
        fail('No network call expected');
      }),
    );
    for (final url in [
      'http://example.invalid',
      'https://user@example.invalid',
      'https://example.invalid?token=other',
      'https://example.invalid/#fragment',
    ]) {
      await expectLater(
        fetcher.fetch(url: url, token: '', now: () => now),
        throwsFormatException,
      );
    }
  });

  test('rejects unavailable, malformed or oversized replies', () async {
    for (final reply in [
      http.Response('[]', 503),
      http.Response('{', 200),
      http.Response('x' * 262145, 200),
    ]) {
      final fetcher = CaregiverGlucoseFetcher(
        () => MockClient((_) async => reply),
      );
      await expectLater(
        fetcher.fetch(
          url: 'https://example.invalid',
          token: '',
          now: () => now,
        ),
        throwsFormatException,
      );
    }
  });

  test('transport errors never include tokens', () async {
    final fetcher = CaregiverGlucoseFetcher(
      () => MockClient((request) async {
        throw StateError(request.url.toString());
      }),
    );
    await expectLater(
      fetcher.fetch(
        url: 'https://example.invalid',
        token: 'synthetic',
        now: () => now,
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Nightscout read failed',
        ),
      ),
    );
  });
}
