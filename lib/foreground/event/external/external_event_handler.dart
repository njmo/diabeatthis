import 'dart:async';

import '../../../common/meal/calculator/calculator_request_command.dart';
import '../../../common/meal/calculator/meal_calculator_request_controller_provider.dart';
import '../../../common/treatments/native_treatment_payloads.dart';
import '../../../common/treatments/raw_treatment_batch_buffer.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../../core/logger/logger.dart';
import '../../../core/notifications/domain/events/aaps_bolus_suggestion_notification.dart';
import '../../task/base/runtime_context.dart';
import '../internal/aaps_carbs_request_notifications_changed.dart';
import '../internal/aaps_carbs_request_snoozed_event.dart';
import '../internal/meal_bolus_continued_manually.dart';
import '../internal/meal_decision_finished.dart';
import '../internal/meal_started_without_extended_carbs.dart';
import 'app/app_event_handler.dart';
import 'external_event.dart';
import 'local_treatments/local_treatments_event.dart';
import 'native_receiver/native_receiver_event_handler.dart';
import 'notification/notification_response_event_handler.dart';

typedef AdditionalForegroundEventHandler =
    bool Function(Map<String, dynamic> event, RuntimeContext context);

class ExternalEventHandler with Logging {
  final AdditionalForegroundEventHandler? handleAdditionalEvent;
  final RuntimeContext _runtimeContext;
  late final RawTreatmentBatchBuffer _treatmentBuffer = RawTreatmentBatchBuffer(
    onBatch: (records) => _nativeReceiverEventHandler.handleTreatments(
      LocalTreatmentsEvent.fromRawPayloads(records),
      _runtimeContext,
    ),
    onPendingWizards: (records) => _nativeReceiverEventHandler.handleTreatments(
      LocalTreatmentsEvent.fromRawPayloads(records),
      _runtimeContext,
    ),
    onError: (error, stackTrace) => logE(
      'Buffered native treatments handling failed',
      error: error,
      stackTrace: stackTrace,
    ),
  );
  final AppEventHandler _appEventHandler;
  final NativeReceiverEventHandler _nativeReceiverEventHandler;
  final NotificationResponseEventHandler _notificationResponseEventHandler;

  ExternalEventHandler(this._runtimeContext, {this.handleAdditionalEvent})
    : _appEventHandler = AppEventHandler(),
      _nativeReceiverEventHandler = NativeReceiverEventHandler(),
      _notificationResponseEventHandler = NotificationResponseEventHandler();

  Future<void> flushPendingTreatments() => _treatmentBuffer.flush();

  Future<void> _continueMealManually(int mealId) async {
    try {
      await _runtimeContext.container
          .read(mealCalculatorRequestControllerProvider)
          .dismissAfterManualContinuation(mealId);
    } catch (error, stackTrace) {
      // The meal continues even if the calculator request cannot be closed.
      logE(
        'Could not close the calculator request after manual continuation',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _runtimeContext.emitEvent(MealBolusContinuedManually(mealId));
    }
  }

  Future<void> _startEatingWithoutExtendedCarbs(int mealId) async {
    try {
      await _runtimeContext.container
          .read(mealCalculatorRequestControllerProvider)
          .startWithoutFirstRequestExtendedCarbs(
            mealId,
            (requested) => _notificationResponseEventHandler.startEating(
              mealId,
              _runtimeContext,
              ignorePendingExtendedCarbs: true,
              // The explicit choice is kept on the meal, together with the
              // start, so its details show that the eCarbs were not given.
              whenStarted: () => _runtimeContext.container
                  .read(databaseProvider)
                  .mealDao
                  .skipFirstRequestExtendedCarbs(mealId, requested),
            ),
          );
    } catch (error, stackTrace) {
      logE(
        'Could not start eating without eCarbs',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void handle(Map<String, dynamic> event) {
    if (handleAdditionalEvent?.call(event, _runtimeContext) ?? false) return;
    if (event['external_event'] == 'app_event' &&
        (event['data'] as Map?)?['app_event'] ==
            CalculatorRequestCommand.type) {
      final command = Map<String, dynamic>.from(
        (event['data'] as Map)['data'] as Map,
      );
      final instruction = AapsBolusSuggestionNotificationEvent.fromPayload(
        Map<String, dynamic>.from(command['event'] as Map),
      );
      final openRequestAt = instruction.openMealRequestAt;
      unawaited(
        _runtimeContext.container
            .read(mealCalculatorRequestControllerProvider)
            .register(
              instruction,
              sessionId: command['sessionId'] as String,
              openedAt: DateTime.fromMillisecondsSinceEpoch(
                command['openedAt'] as int,
              ),
              // Opened for the meal's open request: it may have ended, been
              // replaced or been met before this command arrived.
              matchContext: openRequestAt != null,
              expectedRequestAt: openRequestAt,
            ),
      );
      return;
    }
    final appEvent = event['data'];
    if (event['external_event'] == 'app_event' &&
        appEvent is Map &&
        appEvent['app_event'] == MealBolusContinuedManually.command) {
      final data = appEvent['data'];
      if (data case {'mealId': final int mealId}) {
        unawaited(_continueMealManually(mealId));
      }
      return;
    }
    if (event['external_event'] == 'app_event' &&
        appEvent is Map &&
        appEvent['app_event'] == MealStartedWithoutExtendedCarbs.command) {
      if (appEvent['data'] case {'mealId': final int mealId}) {
        unawaited(_startEatingWithoutExtendedCarbs(mealId));
      }
      return;
    }
    if (event['external_event'] == 'app_event' &&
        appEvent is Map &&
        appEvent['app_event'] == MealDecisionFinished.command) {
      if (appEvent['data'] case {'mealId': final int mealId}) {
        _runtimeContext.emitEvent(MealDecisionFinished(mealId));
      }
      return;
    }
    if (event['external_event'] == 'app_event' &&
        appEvent is Map &&
        appEvent['app_event'] == AapsCarbsRequestSnoozedEvent.command) {
      _runtimeContext.emitEvent(const AapsCarbsRequestSnoozedEvent());
      return;
    }
    if (event['external_event'] == 'app_event' &&
        appEvent is Map &&
        appEvent['app_event'] == AapsCarbsRequestNotificationsChanged.command) {
      _runtimeContext.emitEvent(const AapsCarbsRequestNotificationsChanged());
      return;
    }
    final rawTreatments = nativeTreatmentPayloads(event);
    if (rawTreatments != null) {
      final extended = rawTreatments.where((row) {
        final duration = row['duration'];
        return row['carbs'] != null && duration is num && duration > 0;
      }).length;
      logI(
        'AAPS treatments received: ${rawTreatments.length}, '
        'with extended-carbohydrate fields: $extended',
      );
      _treatmentBuffer.add(rawTreatments);
      return;
    }
    final externalEvent = ExternalEvent.fromJson(event);

    externalEvent.when(
      appEvent: (data) => _appEventHandler.handle(data, _runtimeContext),
      nativeReceiver: (data) =>
          _nativeReceiverEventHandler.handle(data, _runtimeContext),
      notificationEvent: (data) =>
          _notificationResponseEventHandler.handle(data, _runtimeContext),
    );
  }
}
