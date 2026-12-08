/// Persisted, non-sensitive handshake receipt. No grant, token or glucose
/// values may be placed here.
class AppleWatchProvision {
  static const lifetimeMs = 60000;
  static final _noncePattern = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
  );

  const AppleWatchProvision._(this.nonce, this.deadlineMs);
  final String nonce;
  final int deadlineMs;

  static AppleWatchProvision? start(String nonce, int nowMs) {
    final normalized = nonce.toLowerCase();
    if (!_noncePattern.hasMatch(normalized)) return null;
    return AppleWatchProvision._(normalized, nowMs + lifetimeMs);
  }

  static AppleWatchProvision? parse(String? record) {
    final parts = record?.split('|');
    if (parts == null ||
        parts.length != 2 ||
        !_noncePattern.hasMatch(parts.first))
      return null;
    final deadline = int.tryParse(parts.last);
    if (deadline == null) return null;
    return AppleWatchProvision._(parts.first, deadline);
  }

  String encode() => '$nonce|$deadlineMs';

  bool validAt(int nowMs) =>
      deadlineMs > nowMs && deadlineMs <= nowMs + lifetimeMs;

  bool matches(String candidate, int nowMs) =>
      validAt(nowMs) && nonce == candidate.toLowerCase();
}
