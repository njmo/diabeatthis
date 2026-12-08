/// Optional, independent staging gate for silent iPhone background updates.
/// WidgetKit push remains the primary refresh path for iPhone/CarPlay.
const appleLiveActivitySignalClientEnabled = bool.fromEnvironment(
  'APPLE_LIVE_ACTIVITY_SIGNAL_ENABLED',
);
const appleActivitySignalLeaseKey = 'glucose-activity-signal-lease';
const appleActivitySignalMaxMs = 8 * 60 * 60 * 1000;

class AppleActivitySession {
  const AppleActivitySession(this.id, this.expiresAtMs);
  final String id;
  final int expiresAtMs;

  static AppleActivitySession? fromMap(Map<Object?, Object?>? map) {
    final id = map?['id'];
    final expiry = map?['expiresAtMs'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 256 ||
        id.contains('|') ||
        expiry is! int)
      return null;
    return AppleActivitySession(id, expiry);
  }

  bool matches(AppleActivitySession? other) =>
      other?.id == id && other?.expiresAtMs == expiresAtMs;
}

class AppleActivitySignalLease {
  const AppleActivitySignalLease(this.scope, this.session);
  final String scope;
  final AppleActivitySession session;
  int get expiresAtMs => session.expiresAtMs;

  static AppleActivitySignalLease? parse(String? value) {
    if (value == null) return null;
    final last = value.lastIndexOf('|');
    if (last <= 0) return null;
    final prior = value.lastIndexOf('|', last - 1);
    if (prior <= 0) return null;
    final session = AppleActivitySession.fromMap({
      'id': value.substring(prior + 1, last),
      'expiresAtMs': int.tryParse(value.substring(last + 1)),
    });
    if (session == null) return null;
    return AppleActivitySignalLease(value.substring(0, prior), session);
  }

  String encode() => '$scope|${session.id}|$expiresAtMs';

  bool valid(String? currentScope, int nowMs) =>
      scope == currentScope &&
      expiresAtMs > nowMs &&
      expiresAtMs <= nowMs + appleActivitySignalMaxMs;
}
