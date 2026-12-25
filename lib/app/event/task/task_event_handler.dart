import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../common/events/data/task/task_in_app_notification_payload.dart';
import '../../../common/events/data/task/task_state_synchronization_payload.dart';
import '../../../common/meal/calculator/meal_calculator_entries_provider.dart';
import '../../../common/meal/open_meal_completion.dart';
import '../../../common/meal/pending_meal_completion_recovery.dart';
import '../../../common/meal/pending_meal_completion_requests.dart';
import '../../../common/monitoring/meal_wait_status.dart';
import '../../../common/navigation/deferred_ui_action.dart';
import '../../../core/domain/model/meal_status_flow.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../../core/logger/logger.dart';
import '../../../core/notifications/domain/events/notification_event_factory.dart';
import '../../../core/notifications/handlers/notification_response_handler.dart';
import '../../../core/notifications/in_app/in_app_notification_center.dart';
import '../../../features/low_treatment/data/providers/low_treatment_suggestion_visibility_provider.dart';
import '../../../features/low_treatment/presentation/controllers/low_treatment_sheet_launcher.dart';
import '../../../features/meals/data/providers/meal_extended_carb_choices_provider.dart';
import '../../providers/foreground_task_state_provider.dart';
import '../../router/providers/app_router_provider.dart';
import '../bridge/data_synchronization_bridge.dart';
import 'task_event.dart';

class TaskEventHandler with Logging {
  final WidgetRef _ref;
  final DataSynchronizationBridge synchronizationDataBridge;
  bool _recoveringMealCompletion = false;
  bool _disposed = false;
  final Map<int, int> _completionNavigationRevisions = {};

  TaskEventHandler(this._ref)
    : synchronizationDataBridge = DataSynchronizationBridge(_ref);

  late final _lowTreatmentLauncher = LowTreatmentSheetLauncher(
    getContext: () => _ref.read(appRouterProvider).navigatorKey.currentContext,
  );

  late final _mealCompletionLauncher = DeferredUiAction<int>(
    getContext: () => _ref.read(appRouterProvider).navigatorKey.currentContext,
    open: (context, mealId) async {
      final meal = await _ref
          .read(databaseProvider)
          .mealDao
          .getMealById(mealId);
      if (_disposed || !context.mounted) return;
      final requests = _ref.read(pendingMealCompletionRequestsProvider);
      if (meal == null ||
          (!mealStatusesStartingEating.contains(meal.status) &&
              meal.status != 'eating-extra' &&
              !mealStatusReadyToSummarize(meal.status))) {
        await requests.acknowledge(mealId);
        return;
      }
      await openMealCompletion(
        context,
        mealId: mealId,
        router: _ref.read(appRouterProvider),
      );
      _completionNavigationRevisions.update(
        mealId,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      );
      try {
        await requests.acknowledge(mealId);
      } finally {
        if (!_disposed) notifyFinishedEatingConfirmationDismissed(mealId);
      }
    },
  );

  void handle(Map<String, dynamic> event) {
    logI('Received event: $event');
    final appEvent = TaskEvent.fromJson(event);

    switch (appEvent) {
      case TaskInAppNotificationEvent(data: final payload):
        logI('Showing notification: $payload');

        final event = NotificationEventFactory().fromPayload(
          payload.type,
          payload.data,
        );
        // The service already prepared, recorded and acknowledged the event;
        // the UI only renders it.
        unawaited(
          _ref
              .read(inAppNotificationCenterProvider.notifier)
              .present(
                event,
                retryOf: payload.data[notificationRetryOfKey] as int?,
                retryClaim: payload.data[notificationRetryClaimKey] as int?,
              ),
        );
        break;
      case TaskNotificationInboxChangedEvent(data: final payload):
        final center = _ref.read(inAppNotificationCenterProvider.notifier);
        if (payload.dismissAll) {
          unawaited(center.cancelAll());
        } else if (payload.dismissedIds.isEmpty) {
          unawaited(center.refresh());
        } else {
          for (final id in payload.dismissedIds) {
            unawaited(center.cancel(id));
          }
        }
        break;
      case TaskDataSynchronizationEvent(data: final payload):
        synchronizationDataBridge.handle(payload);
        break;
      case TaskStateSynchronizationEvent(data: final payload):
        logI('Received task state synchronization: $payload');
        payload.when(
          carbsRequestChanged: () =>
              _ref.invalidate(lowTreatmentSuggestionVisibilityProvider),
          mealWaitChanged: () {
            _ref.invalidate(mealWaitStatusProvider);
            _ref.invalidate(mealCalculatorEntriesProvider);
            _ref.invalidate(mealFirstRequestAmountsProvider);
            _ref.invalidate(mealExtendedCarbChoicesProvider);
          },
          alive: (data) {
            _ref.read(foregroundTaskStateProvider.notifier).setAlive(data);
          },
        );
        break;
      case TaskOpenLowTreatmentEvent():
        _lowTreatmentLauncher.requestOpen();
        break;
      case TaskOpenMealCompletionEvent(data: final payload):
        _mealCompletionLauncher.request(payload.mealId);
        break;
    }
  }

  void retryPendingUiActions() {
    _ref.invalidate(mealCalculatorEntriesProvider);
    _ref.invalidate(mealFirstRequestAmountsProvider);
    _ref.invalidate(mealExtendedCarbChoicesProvider);
    _ref.invalidate(mealWaitStatusProvider);
    _ref.invalidate(lowTreatmentSuggestionVisibilityProvider);
    _lowTreatmentLauncher.retryPending();
    _mealCompletionLauncher.retryPending();
    unawaited(recoverPendingMealCompletions());
  }

  Future<void> recoverPendingMealCompletions() async {
    if (_disposed || _recoveringMealCompletion) return;
    _recoveringMealCompletion = true;
    final navigationRevisions = Map<int, int>.from(
      _completionNavigationRevisions,
    );
    try {
      final pending = await PendingMealCompletionRecovery(
        database: _ref.read(databaseProvider),
        requests: _ref.read(pendingMealCompletionRequestsProvider),
      ).recover(replayFresh: replayFinishedEatingConfirmation);
      if (_disposed) return;
      for (final mealId in pending) {
        if (_completionNavigationRevisions[mealId] !=
            navigationRevisions[mealId]) {
          continue;
        }
        _mealCompletionLauncher.request(mealId);
      }
    } catch (error, stackTrace) {
      logE(
        'Could not recover meal completion navigation',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _recoveringMealCompletion = false;
    }
  }

  void dispose() {
    _disposed = true;
    _lowTreatmentLauncher.dispose();
    _mealCompletionLauncher.dispose();
  }
}
