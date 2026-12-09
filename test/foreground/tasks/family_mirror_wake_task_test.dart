import 'dart:async';

import 'package:diabeatthis/foreground/event/internal/data_available_event.dart';
import 'package:diabeatthis/foreground/runtime/workflow_scheduler.dart';
import 'package:diabeatthis/foreground/task/tasks/family_mirror_wake_task.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wakes the mirror once per AAPS data rhythm', () {
    fakeAsync((time) {
      final container = ProviderContainer();
      final scheduler = WorkflowScheduler();
      final context = scheduler.createContext(container);
      var wakes = 0;
      scheduler.startTask(FamilyMirrorWakeTask(wake: () => wakes++), context);
      time.flushMicrotasks();
      expect(wakes, 0);

      context.emitEvent(DataAvailableEvent<int>(120));
      time.flushMicrotasks();
      expect(wakes, 1);

      // Device status usually follows the glucose reading.
      time.elapse(const Duration(seconds: 20));
      context.emitEvent(DataAvailableEvent<String>('device status'));
      time.flushMicrotasks();
      expect(wakes, 1);

      time.elapse(const Duration(minutes: 5));
      expect(wakes, 1, reason: 'No timer of its own: only AAPS data wakes it');
      context.emitEvent(DataAvailableEvent<int>(121));
      time.flushMicrotasks();
      expect(wakes, 2);
      expect(time.pendingTimers, isEmpty);

      unawaited(scheduler.dispose());
      container.dispose();
      time.flushMicrotasks();
    });
  });
}
