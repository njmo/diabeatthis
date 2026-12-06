import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/observers/riverpod_debug_observer.dart';
import '../../common/app_mode/application_device_mode.dart';
import '../../common/events/data/task/task_state_synchronization_payload.dart';
import '../../common/family_sync/family_workflow_guard.dart';
import '../../common/family_sync/request_family_mirror_sync.dart';
import '../../common/family_sync/typed_family_mirror_ui_provider.dart';
import '../../common/family_sync/typed_family_mirror_ui_runtime.dart';
import '../../common/l10n/application_language.dart';
import '../../common/meal/calculator/meal_calculator_request_controller_provider.dart';
import '../../common/meal_advisor/meal_decision_preferences_provider.dart';
import '../../core/data/provider/shared_prefs_provider.dart';
import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/drift/providers/database_provider.dart';
import '../../core/firebase/initialize_family_firebase.dart';
import '../../core/logger/logger.dart';
import '../../core/notifications/controllers/notifications_controller_impl.dart';
import '../../core/notifications/providers/notifications_controller_provider.dart';
import '../collector/device_status_collector.dart';
import '../collector/foreground_collector.dart';
import '../collector/glucose_collector.dart';
import '../collector/meal_status_collector.dart';
import '../collector/next_activity_collector.dart';
import '../collector/next_meal_collector.dart';
import '../collector/treatments_collector.dart';
import '../event/external/external_event_handler.dart';
import '../providers/task_event_router_provider.dart';
import '../synchronization/synchronization_cache_controller.dart';
import '../task/base/collector_context.dart';
import '../task/tasks/aaps_carbs_request_monitor_task.dart';
import '../task/tasks/activity_monitor_task/activity_monitor_task.dart';
import '../task/tasks/activity_schedule_task.dart';
import '../task/tasks/family_mirror_wake_task.dart';
import '../task/tasks/low_treatment_handoff_task.dart';
import '../task/tasks/low_treatment_upload_task.dart';
import '../task/tasks/meal_monitor_task/meal_monitor_task.dart';
import '../task/tasks/service_status_updater_task.dart';
import 'foreground_runtime_disposer.dart';
import 'workflow_scheduler.dart';

class MyTaskHandler extends TaskHandler with Logging {
  MyTaskHandler({this.handleAdditionalEvent});

  final AdditionalForegroundEventHandler? handleAdditionalEvent;

  bool isUiRunning = false;
  bool _isStopping = false;

  ProviderContainer? _container;
  ProviderSubscription<TypedFamilyMirrorUiRuntime?>? _typedFamilyMirror;
  bool _startingTypedFamilyMirror = false;
  ExternalEventHandler? _externalEventHandler;
  WorkflowScheduler? _taskScheduler;
  List<ForegroundCollector>? _collectors;
  final List<Object> _pendingData = [];

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    logI('onStart(starter: $starter)');
    _isStopping = false;
    final deviceMode = await loadApplicationDeviceMode();
    if (_isStopping) return;
    if (deviceMode == ApplicationDeviceMode.caregiver) {
      _isStopping = true;
      await FlutterForegroundTask.stopService();
      return;
    }

    _container = ProviderContainer(
      observers: [if (kDebugMode) RiverpodDebugObserver(env: 'fg')],
      overrides: [
        typedMirrorForegroundContainerProvider.overrideWithValue(true),
      ],
    );

    LogRuntimeConfig.configure(enableBuffer: true, capacity: 20000);
    await initializeLanguageStringsFromPreferences();
    _container!.read(mealDecisionPreferencesProvider);
    await _container!.read(sharedPrefsProvider.future);
    if (_isStopping) return;

    _taskScheduler = WorkflowScheduler();

    final runtimeContext = _taskScheduler!.createContext(_container!);
    _externalEventHandler = ExternalEventHandler(
      runtimeContext,
      handleAdditionalEvent: handleAdditionalEvent,
    );
    unawaited(
      _container!.read(mealCalculatorRequestControllerProvider).refresh(),
    );
    _container!
        .read(taskEventRouterProvider)
        .send(const TaskStateSynchronizationPayload.alive(data: true));

    final cacheInit = _container!
        .read(synchronizationCacheControllerProvider)
        .init(_container!);
    _flushPendingData();
    unawaited(cacheInit);

    final collectorContext = CollectorContext.fromRuntimeContext(
      runtimeContext,
    );

    unawaited(_startTypedFamilyMirror());
    _container!
        .read(familyWorkflowGuardProvider)
        .attach(_container!.read(databaseProvider));

    final tasks = [
      ServiceStatusUpdaterTask(),
      MealMonitorTask(),
      ActivityMonitorTask(),
      const ActivityScheduleTask(),
      const AapsCarbsRequestMonitorTask(),
      const LowTreatmentHandoffTask(),
      const LowTreatmentUploadTask(),
      FamilyMirrorWakeTask(
        wake: () => _typedFamilyMirror?.read()?.requestSync(),
      ),
    ];
    for (final task in tasks) {
      _taskScheduler!.startTask(task, runtimeContext);
    }

    _collectors = [
      GlucoseCollector(),
      DeviceStatusCollector(),
      NextActivityCollector(),
      NextMealCollector(),
      MealStatusCollector(),
      TreatmentsCollector(),
    ];
    for (final collector in _collectors!) {
      collector.start(collectorContext);
    }
  }

  @override
  Future<void> onRepeatEvent(DateTime timestamp) async {
    final container = _container;
    if (_isStopping || container == null) return;
    unawaited(_startTypedFamilyMirror());
    final controller = container.read(
      notificationsControllerForegroundProvider,
    );
    if (controller is NotificationsControllerImpl) {
      await controller.processDueRetries();
    }
  }

  Future<void> _startTypedFamilyMirror() async {
    final container = _container;
    if (!typedMirrorForegroundEnabled ||
        _isStopping ||
        container == null ||
        _startingTypedFamilyMirror ||
        _typedFamilyMirror != null) {
      return;
    }
    _startingTypedFamilyMirror = true;
    try {
      await initializeFamilyFirebase().timeout(const Duration(seconds: 15));
      if (_isStopping || !identical(container, _container)) return;
      container.invalidate(firestoreProvider);
      _typedFamilyMirror = container.listen(
        typedFamilyMirrorUiRuntimeProvider,
        (_, _) {},
      );
    } catch (error) {
      final code = error is PlatformException
          ? error.code
          : error.runtimeType.toString();
      logW('Could not initialize the typed family mirror ($code)');
    } finally {
      _startingTypedFamilyMirror = false;
    }
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _isStopping = true;
    _typedFamilyMirror?.read()?.dispose();
    _typedFamilyMirror?.close();
    _typedFamilyMirror = null;
    try {
      await _externalEventHandler?.flushPendingTreatments();
      await ForegroundRuntimeDisposer().dispose(
        scheduler: _taskScheduler,
        collectors: _collectors ?? const [],
        container: _container,
      );
    } finally {
      _collectors = null;
      _container = null;
      _externalEventHandler = null;
      _taskScheduler = null;
      _pendingData.clear();
    }

    logI('onDestroy(isTimeout: $isTimeout)');
  }

  @override
  void onReceiveData(Object data) {
    if (_isStopping) return;
    if (data == familyMirrorAppOpenedRequest) {
      _typedFamilyMirror?.read()?.wakeOnAppOpened();
      return;
    }
    if (data == familyMirrorSyncRequest || data == familyMirrorCancelRequest) {
      final typed = _typedFamilyMirror?.read();
      if (data == familyMirrorCancelRequest) typed?.cancelPendingRun();
      typed?.requestSync();
      return;
    }
    final handler = _externalEventHandler;
    if (handler == null) {
      logI('External event handler is not ready, queueing data');
      _pendingData.add(data);
      return;
    }

    _handleData(handler, data);
  }

  void _flushPendingData() {
    final handler = _externalEventHandler;
    if (handler == null || _pendingData.isEmpty) return;

    logI('Flushing ${_pendingData.length} pending app events');
    final data = List<Object>.from(_pendingData);
    _pendingData.clear();

    for (final item in data) {
      _handleData(handler, item);
    }
  }

  void _handleData(ExternalEventHandler handler, Object data) {
    try {
      if (data is String) {
        final map = jsonDecode(data) as Map<String, dynamic>;
        handler.handle(map);
        return;
      }

      logW('Unsupported data type: ${data.runtimeType}');
    } catch (e, st) {
      logE('Error handling data: $e\n$st');
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    logI('onNotificationButtonPressed: $id');
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }
}
