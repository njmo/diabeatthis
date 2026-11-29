import 'package:clock/clock.dart';

import '../../../../../common/events/data/notification/eat_now_response_event.dart';
import '../../../../../common/events/data/task/task_state_synchronization_payload.dart';
import '../../../../../common/meal/calculator/meal_calculator_request_controller_provider.dart';
import '../../../../../common/monitoring/meal_monitoring_phase.dart';
import '../../../../../common/monitoring/meal_wait_status.dart';
import '../../../../../common/notifications/meal_notification_cancellation.dart';
import '../../../../../core/drift/providers/database_provider.dart';
import '../../../../../core/logger/logger.dart';
import '../../../../../core/notifications/base/notifications_controller.dart';
import '../../../../../core/notifications/domain/events/eat_now_event_notification.dart';
import '../../../../../core/notifications/providers/notifications_controller_provider.dart';
import '../../../../../features/dashboard/data/providers/meal_advisor_result_provider.dart';
import '../../../../../features/dashboard/data/utils/meal_advisor.dart'
    show MealDecision;
import '../../../../../features/meals/data/providers/meal_database_provider.dart';
import '../../../../../features/meals/data/providers/meal_status_history_provider.dart';
import '../../../../event/internal/meal_status_changed_event.dart';
import '../../../../event/model/foreground_event.dart';
import '../../../../providers/device_status_value_provider.dart';
import '../../../../providers/task_event_router_provider.dart';
import '../../../base/runtime_context.dart';
import '../helpers/meal_completion_requirements.dart';
import '../meal_monitor_context.dart';
import 'detect_finished_eating_executor.dart';
import 'meal_monitor_state_executor.dart';
import 'new_meal_check_executor.dart';

class BolusThenWaitExecutor extends MealMonitorStateExecutor with Logging {
  static const _defaultRecommendedMinutes = 15;

  int? recommendedMinutes;
  bool isManual;
  bool confirmImmediately;
  final bool alreadyWaiting;
  MealWaitStatus? _publishedWait;

  BolusThenWaitExecutor({
    this.recommendedMinutes,
    this.isManual = false,
    this.confirmImmediately = false,
    this.alreadyWaiting = false,
  });

  @override
  List<Type> get interruptableEvents => [
    MealStartedEatingEvent,
    MealBolusedEatingEvent,
    MealWaitedEatingEvent,
  ];

  @override
  bool shouldInterrupt(
    ForegroundEvent event,
    MealMonitorContext mealMonitorContext,
  ) {
    logI("BolusThenWaitExecutor shouldInterrupt ${event.runtimeType}");
    if (event is MealStatusChangedEvent) {
      return event.mealId == mealMonitorContext.activeMeal!.id;
    }
    return true;
  }

  @override
  Future<void> cleanup(
    RuntimeContext runtimeContext,
    MealMonitorContext mealMonitorContext,
  ) {
    logI("MealMonitorStateWaitAfterBolus cleanup");
    return Future.value();
  }

  @override
  Future<MealMonitorStateExecutor> execute(
    RuntimeContext runtimeContext,
    MealMonitorContext mealMonitorContext,
  ) async {
    try {
      return await _execute(runtimeContext, mealMonitorContext);
    } finally {
      await _publishWait(runtimeContext, null);
    }
  }

  Future<void> _publishWait(
    RuntimeContext runtime,
    MealWaitStatus? value,
  ) async {
    if (value == _publishedWait) return;
    try {
      await writeMealWaitStatus(value);
      _publishedWait = value;
      runtime.container
          .read(taskEventRouterProvider)
          .send(const TaskStateSynchronizationPayload.mealWaitChanged());
    } catch (error) {
      logW('Could not publish the meal wait state: $error');
    }
  }

  Future<MealMonitorStateExecutor> _execute(
    RuntimeContext runtimeContext,
    MealMonitorContext mealMonitorContext,
  ) async {
    mealMonitorContext.publishStatus(
      runtimeContext,
      MealMonitoringPhase.waitingToEat,
    );
    logI("MealMonitorStateWaitAfterBolus");
    logI("Meal scheduled on ${mealMonitorContext.activeMeal!.plannedAt}");
    final notificationProvider = runtimeContext.container.read(
      notificationsControllerForegroundProvider,
    );
    var triggeredByUser = false;
    var waitEnded = false;

    // it means that user manually went through starting the meal earlier than
    // planned.
    if (recommendedMinutes == null) {
      logI("User manually went through starting the meal earlier than planned");
      final mealAdvice = await runtimeContext.container.read(
        getMealAdviceProvider(mealMonitorContext.activeMeal!).future,
      );
      mealMonitorContext.throwIfStopped(runtimeContext);
      isManual = mealAdvice?.source == 'manual';
      confirmImmediately = mealAdvice?.decision == MealDecision.bolusAndEatNow;
      final recommendedWait = confirmImmediately
          ? 0
          : mealAdvice?.wait?.recommendedMinutes;

      if (recommendedWait == null) {
        logI(
          "Problem gathering meal wait advice, using default $_defaultRecommendedMinutes minutes",
        );
      } else {
        logI("Recommended wait: $recommendedWait minutes");
      }
      recommendedMinutes = recommendedWait ?? _defaultRecommendedMinutes;
      triggeredByUser = true;
      logI("Now will wait for $recommendedMinutes minutes");
    }

    if (!triggeredByUser && !alreadyWaiting) {
      await runtimeContext.container.read(
        updateMealProvider(
          mealMonitorContext.activeMeal!,
          'bolused-waiting',
        ).future,
      );
    }

    mealMonitorContext.throwIfStopped(runtimeContext);
    logI("Bolus already recorded, starting wait after bolus");
    var waitStartedAt = clock.now();
    if (triggeredByUser) {
      waitStartedAt = mealMonitorContext.activeMeal!.updatedAt ?? waitStartedAt;
    }
    if (runtimeContext.container.read(databaseProvider.exists) &&
        runtimeContext.container.read(databaseProvider).hasOpened) {
      final recordedStart = await runtimeContext.container.refresh(
        mealStatusStartedAtProvider(
          MealStatusStartedAtRequest(
            mealId: mealMonitorContext.activeMeal!.id,
            status: 'bolused-waiting',
          ),
        ).future,
      );
      if (recordedStart != null) waitStartedAt = recordedStart;
    }
    mealMonitorContext.throwIfStopped(runtimeContext);
    logI("Waiting for $recommendedMinutes minutes before showing eat now");
    final waitDeadline = waitStartedAt.add(
      Duration(minutes: recommendedMinutes!),
    );
    final container = runtimeContext.container;
    final mealId = mealMonitorContext.activeMeal!.id;
    final calculator =
        container.read(databaseProvider.exists) ||
            container.read(mealCalculatorRequestControllerProvider.exists)
        ? container.read(mealCalculatorRequestControllerProvider)
        : null;
    Future<bool> publishProgress({DateTime? deadline}) async {
      final pending =
          deadline == null &&
          (await calculator?.hasPendingScheduledExtendedCarbs(mealId) ?? false);
      mealMonitorContext.throwIfStopped(runtimeContext);
      await _publishWait(runtimeContext, (
        mealId: mealId,
        startedAt: waitStartedAt,
        deadline: deadline ?? waitDeadline,
        waitingForExtendedCarbs: pending,
      ));
      return pending;
    }

    while (clock.now().isBefore(waitDeadline)) {
      await publishProgress();
      final deviceStatus = isManual
          ? null
          : runtimeContext.container.read(deviceStatusValueProvider);
      if (deviceStatus != null) {
        final tick = int.tryParse(deviceStatus.tick) ?? 0;
        logI(
          "Blood sugar value: ${deviceStatus.bg} read at ${deviceStatus.date.toIso8601String()} tick $tick",
        );
        if (tick < -10 && deviceStatus.bg < 180) {
          logI("Can eat earlier, sugar drops faster than usual");
          if (triggeredByUser) {
            logI("Cancelling scheduled notifications");
            await notificationProvider.cancelMealNotifications(
              mealMonitorContext.activeMeal!.id,
            );
            mealMonitorContext.throwIfStopped(runtimeContext);
          }

          final finalWaitTime = _elapsedWaitMinutes(waitStartedAt);
          logI("Updating final wait time to $finalWaitTime");
          runtimeContext.container.read(
            updateFinalWaitTimeProvider(
              mealMonitorContext.activeMeal!,
              finalWaitTime,
            ),
          );
          waitEnded = true;
          break;
        }

        logI("Waiting before next reading");
      }

      final remaining = waitDeadline.difference(clock.now());
      if (remaining <= Duration.zero) {
        break;
      }
      final readingInterval = calculator == null
          ? const Duration(minutes: 5)
          : mealRequirementRefreshInterval;
      await runtimeContext.waitForDuration(
        remaining < readingInterval ? remaining : readingInterval,
      );
      logI("wait end ");
    }

    if (!waitEnded) {
      await waitForMealCompletionRequirements(
        runtimeContext,
        mealMonitorContext,
        hasPendingRequirements: publishProgress,
      );
    } else {
      await publishProgress(deadline: clock.now());
    }

    logI("triggered by user: $triggeredByUser, wait ended: $waitEnded");
    logI("Bolus wait completed, showing eat now notification");

    logI("Waiting for response");
    final response = await _waitForEatNowResponse(
      runtimeContext: runtimeContext,
      notificationProvider: notificationProvider,
      mealId: mealMonitorContext.activeMeal!.id,
      showInitialNotification: true,
      waitStartedAt: waitStartedAt,
      mealMonitorContext: mealMonitorContext,
    );
    if (response == null) {
      logI("No response from user, checking next meal");
      return NewMealCheckExecutor();
    }

    logI("Received response from user");
    return response.when<Future<MealMonitorStateExecutor>>(
      eating: (_) async {
        logI("Used agreed meal");
        await runtimeContext.container.read(
          updateMealProvider(
            mealMonitorContext.activeMeal!,
            confirmImmediately ? 'bolused-eating' : 'waited-eating',
          ).future,
        );
        mealMonitorContext.throwIfStopped(runtimeContext);
        return DetectFinishedEatingExecutor(shouldBolus: false);
      },
      dismiss: (_) async {
        logI("Used dismissed meal, clicked on notification");
        return NewMealCheckExecutor();
      },
      empty: (_) async {
        logI(
          "User manually clicked on notification, he will probably continue in-app",
        );
        return NewMealCheckExecutor();
      },
    );
  }

  Future<EatNowResponseEvent?> _waitForEatNowResponse({
    required RuntimeContext runtimeContext,
    required NotificationsController notificationProvider,
    required int mealId,
    required bool showInitialNotification,
    required DateTime waitStartedAt,
    required MealMonitorContext mealMonitorContext,
  }) async {
    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final shouldShowNotification = attempt > 0 || showInitialNotification;
      if (shouldShowNotification) {
        logI("Showing eat now notification attempt ${attempt + 1}");
        await notificationProvider.cancelMealNotifications(mealId);
        mealMonitorContext.throwIfStopped(runtimeContext);
        await notificationProvider.show(
          EatNowNotificationEvent(
            mealId: mealId,
            minutes: _elapsedWaitMinutes(waitStartedAt),
            confirmImmediately: confirmImmediately,
          ),
        );
        mealMonitorContext.throwIfStopped(runtimeContext);
      }

      final response = await runtimeContext
          .waitForEventWithTimeoutOrNull<EatNowResponseEvent>(
            Duration(minutes: 10),
            predicate: (event) => event.mealId == mealId,
          );
      if (response != null) {
        return response;
      }
    }
    await notificationProvider.cancelMealNotifications(mealId);
    return null;
  }

  int _elapsedWaitMinutes(DateTime waitStartedAt) {
    final elapsed = clock.now().difference(waitStartedAt).inMinutes;
    if (elapsed < 0) {
      return 0;
    }
    return elapsed;
  }
}
