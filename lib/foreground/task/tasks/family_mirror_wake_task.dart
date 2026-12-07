import 'package:clock/clock.dart';

import '../../event/internal/data_available_event.dart';
import '../base/runtime_context.dart';
import '../base/workflow_task.dart';

/// Wakes the family mirror on the AAPS data rhythm (glucose and device
/// status, roughly every five minutes), while the device is awake anyway.
///
/// The wake only publishes records queued in SQLite, e.g. by the UI's
/// connection when its explicit request did not reach the service. It never
/// polls Firestore: caregiver operations arrive through server watches.
class FamilyMirrorWakeTask extends WorkflowTask {
  FamilyMirrorWakeTask({
    required this.wake,
    this.minInterval = const Duration(minutes: 4),
  });

  final void Function() wake;

  /// Glucose and device status usually arrive together; one wake is enough.
  final Duration minInterval;

  @override
  Future<void> run(RuntimeContext context) async {
    final inbox = context.openEventInbox<DataAvailableEvent<Object?>>();
    DateTime? lastWake;
    try {
      while (!context.isCancelled) {
        await inbox.nextBatch();
        final now = clock.now();
        final last = lastWake;
        if (last != null && now.difference(last).abs() < minInterval) continue;
        lastWake = now;
        wake();
      }
    } finally {
      inbox.close();
    }
  }
}
