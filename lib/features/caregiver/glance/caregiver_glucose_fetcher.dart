import 'dart:convert';

import 'package:http/http.dart' as http;

import 'caregiver_glucose_reading.dart';

/// Isolated read-only request; no treatments, uploads or patient runtime.
final class CaregiverGlucoseFetcher {
  const CaregiverGlucoseFetcher(this.createClient);

  /// Factory of an owned client for each request, closed on timeout or failure.
  final http.Client Function() createClient;

  Future<CaregiverGlucoseReading?> fetch({
    required String url,
    required String token,
    required DateTime Function() now,
    CaregiverGlucoseReading? previous,
  }) async {
    final base = secureNightscoutBase(url);
    final uri = base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/api/v1/entries.json',
      queryParameters: {
        'count': '12',
        'find[type]': 'sgv',
        if (token.trim().isNotEmpty) 'token': token.trim(),
      },
    );
    final request = http.Request('GET', uri)..followRedirects = false;
    final client = createClient();
    // Do not propagate transport errors containing URLs or credentials.
    try {
      return await (() async {
        final response = await client.send(request);
        if (response.statusCode != 200) {
          await response.stream.listen(null).cancel();
          throw const FormatException('Nightscout unavailable');
        }
        final bytes = <int>[];
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > 262144) {
            throw const FormatException('Nightscout response too large');
          }
          bytes.addAll(chunk);
        }
        final data = jsonDecode(utf8.decode(bytes));
        if (data is! List) throw const FormatException('Invalid response');
        return CaregiverGlucoseReading.fromNightscout(
          data,
          now: now(),
          previous: previous,
        );
      })().timeout(const Duration(seconds: 12));
    } catch (_) {
      throw const FormatException('Nightscout read failed');
    } finally {
      client.close();
    }
  }
}

/// Shared by opt-in validation and the actual request.
Uri secureNightscoutBase(String url) {
  final base = Uri.tryParse(url.trim());
  if (base == null ||
      base.scheme != 'https' ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment) {
    throw const FormatException('Invalid secure Nightscout connection');
  }
  return base;
}
