import '../../../core/domain/model/glucose.dart';
import 'caregiver_glucose_reading.dart';

/// In-memory gate for signal-only publication. The server independently limits
/// writes, including after a process restart. Never serializes a glucose sample.
final class GlucoseSignalThrottle {
  DateTime? _lastAttempt;
  DateTime? _lastMeasurement;
  bool _busy = false;

  bool begin(Glucose reading, DateTime now) {
    if (_busy ||
        reading.type != GlucoseType.cgm ||
        reading.sgv <= 0 ||
        reading.date.isAfter(now.add(CaregiverGlucoseReading.clockTolerance)) ||
        now.difference(reading.date) >= const Duration(minutes: 7) ||
        (_lastMeasurement != null &&
            !reading.date.isAfter(_lastMeasurement!)) ||
        (_lastAttempt != null &&
            now.difference(_lastAttempt!) < const Duration(seconds: 250))) {
      return false;
    }
    _busy = true;
    return true;
  }

  void finish(
    DateTime measuredAt, {
    required bool sent,
    DateTime? attemptedAt,
  }) {
    if (attemptedAt != null) _lastAttempt = attemptedAt;
    if (sent) _lastMeasurement = measuredAt;
    _busy = false;
  }
}
