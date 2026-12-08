import 'caregiver_glucose_reading.dart';

/// The native presentation must additionally fence every write by scope
/// generation, including writes racing another Flutter engine.
Future<void> runScopedGlucoseRefresh({
  required Future<bool> Function() authorized,
  required Future<bool> Function() stillLocal,
  required Future<CaregiverGlucoseReading?> Function() fetch,
  required Future<bool> Function(CaregiverGlucoseReading) publish,
  Future<void> Function()? retryDelay,
  required Future<void> Function() clear,
}) async {
  if (!await authorized() || !await stillLocal()) {
    await clear();
    return;
  }
  final reading = await fetch();
  if (!await authorized() || !await stillLocal()) {
    await clear();
    return;
  }
  final accepted = reading != null && await publish(reading);
  if (accepted || retryDelay == null) return;
  // A signal can precede the source upload. One bounded retry only; recheck
  // consent and the local generation before every network request and write.
  await retryDelay();
  if (!await authorized() || !await stillLocal()) {
    await clear();
    return;
  }
  final retry = await fetch();
  if (!await authorized() || !await stillLocal()) {
    await clear();
    return;
  }
  if (retry != null) await publish(retry);
}
