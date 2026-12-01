import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/model/meal.dart';
import '../../../features/activity/data/models/activity_log_summary_data.dart';
import '../../../features/caregiver/data/caregiver_visible_state_provider.dart';
import '../../../features/dashboard/data/providers/dashboard_activity_clock_provider.dart';
import '../../../features/dashboard/data/providers/dashboard_meals_provider.dart';
import '../../../features/dashboard/domain/use_cases/build_dashboard_status_use_case.dart';
import '../../../features/dashboard/presentation/controllers/dashboard_controller.dart';
import '../../../features/dashboard/presentation/widgets/dashboard_status_card.dart';
import '../../../features/meals/presentation/widgets/meal_progress/meal_schedule_tile.dart';
import '../../app_mode/application_device_mode.dart';
import '../../app_mode/application_permissions.dart';
import '../../auth/google_authentication_providers.dart';
import '../../l10n/language.dart';
import '../../meal/meal_add_on_progress.dart';
import '../../meal_advisor/presentation/remote/meal_decision_remote_meal_action.dart';
import '../../meal_advisor/remote/meal_decision_remote_controller.dart';
import '../../presentation/collections/controllers/meal_history_provider.dart';
import '../../presentation/dashboard/dashboard_card_padding.dart';
import '../../presentation/dashboard/dashboard_home_view.dart';
import '../../presentation/dashboard/dashboard_meal_sections.dart';
import '../../widgets/analysis_error_notice.dart';
import '../family_access_scope.dart';
import '../family_activity_history_reader.dart';
import '../family_meal_history_reader.dart';
import '../family_planning_controller.dart';
import '../family_planning_session_provider.dart';
import '../family_planning_view.dart';
import '../remote_database_provider.dart';
import 'family_active_meal_card.dart';
import 'family_activity_log_card.dart';
import 'family_collections_body.dart';
import 'family_plan_status_card.dart';
import 'family_planned_activity_card.dart';
import 'family_planned_meal_card.dart';
import 'family_planning_actions.dart';
import 'family_record_page.dart';

class FamilyPlanningPage extends ConsumerStatefulWidget {
  const FamilyPlanningPage({
    super.key,
    this.embedded = false,
    this.view = FamilyPlanningView.all,
    this.header,
    this.headerBuilder,
  });
  final bool embedded;
  final FamilyPlanningView view;
  final Widget? header;
  final Widget Function(bool busy, bool failed, bool ready)? headerBuilder;
  @override
  ConsumerState<FamilyPlanningPage> createState() => FamilyPlanningPageState();
}

class FamilyPlanningPageState extends ConsumerState<FamilyPlanningPage>
    with WidgetsBindingObserver {
  FamilyPlanningController? _controller;
  late MealHistoryReader _mealHistoryReader;
  FamilyPlanningController get controller => _controller!;
  final subscriptions = <StreamSubscription>[];
  Timer? retry;
  bool active = true;
  String? listeningUid;
  final streamHealth = <FamilyPlanningSignal, bool>{};
  bool get cloudConnected => FamilyPlanningSignal.values.every(
    (signal) => streamHealth[signal] == true,
  );
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void changed() {
    if (!mounted) return;
    setState(() {});
    if (controller.failed && active && retry == null) {
      retry = Timer(const Duration(seconds: 15), () {
        retry = null;
        if (mounted && active) start();
      });
    } else if (!controller.failed) {
      retry?.cancel();
      retry = null;
    }
  }

  void stop() {
    retry?.cancel();
    retry = null;
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    subscriptions.clear();
    streamHealth.clear();
  }

  void start() {
    if (!mounted || !active) return;
    stop();
    final remote = ref.read(
      remoteDatabaseProvider(ref.read(remoteDatabaseConfigProvider)),
    );
    final uid = remote?.currentUid();
    listeningUid = uid;
    if (remote == null || uid == null || controller.currentUid() != uid) return;
    final observed = controller;
    if (observed.failed) unawaited(observed.refresh());

    for (final signal in FamilyPlanningSignal.values) {
      streamHealth[signal] = false;
      subscriptions.add(
        remote
            .watchPlanningSignal(signal, uid)
            .listen(
              (event) {
                if (mounted && active && listeningUid == uid) {
                  setState(() => streamHealth[signal] = !event.fromCache);
                }
                if (!event.fromCache &&
                    mounted &&
                    active &&
                    listeningUid == uid &&
                    identical(observed, _controller)) {
                  if (signal == FamilyPlanningSignal.mirror) {
                    unawaited(observed.refreshMirrorForSignal(event.data));
                  } else {
                    unawaited(observed.refreshPlanSignal());
                  }
                }
              },
              onError: (Object error) {
                if (mounted &&
                    active &&
                    identical(observed, _controller) &&
                    observed.currentUid() == uid) {
                  observed.markUnavailable();
                }
              },
            ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) {
      start();
    } else {
      stop();
    }
  }

  @override
  void dispose() {
    stop();
    WidgetsBinding.instance.removeObserver(this);
    _controller?.removeListener(changed);
    super.dispose();
  }

  FamilyPlanningActions get _actions =>
      FamilyPlanningActions(context, ref, controller);

  Future<void> edit(
    String type, {
    int? targetId,
    Map<String, dynamic>? initial,
  }) => _actions.edit(type, targetId: targetId, initial: initial);

  Map<String, dynamic> mealValues(Map payload) => _actions.mealValues(payload);

  bool sameDay(int timestamp, DateTime day) =>
      DateUtils.isSameDay(DateTime.fromMillisecondsSinceEpoch(timestamp), day);
  bool get homeLayout =>
      widget.embedded && widget.view == FamilyPlanningView.home;
  bool get showMeals => [
    FamilyPlanningView.all,
    FamilyPlanningView.home,
    FamilyPlanningView.meals,
  ].contains(widget.view);
  bool get showActivities => [
    FamilyPlanningView.all,
    FamilyPlanningView.activities,
  ].contains(widget.view);
  bool get showRequests => [
    FamilyPlanningView.all,
    FamilyPlanningView.home,
    FamilyPlanningView.meals,
    FamilyPlanningView.activities,
  ].contains(widget.view);
  List<Map<String, dynamic>> visibleOccurrences(
    DateTime now,
    int? dashboardActivityId,
  ) =>
      controller.ofKind('activityOccurrences').where((row) {
        final p = row['payload'] as Map;
        if (!['pending', 'planned'].contains(p['status'])) return false;
        final logId = p['activity_log_id'];
        final log = controller.rows['activityLogs/$logId']?['payload'] as Map?;
        if (log != null &&
            (logId == dashboardActivityId ||
                (log['started_at'] as int) <= now.millisecondsSinceEpoch)) {
          return false;
        }
        return widget.view != FamilyPlanningView.home ||
            sameDay(p['started_at'] as int, now);
      }).toList()..sort(
        (a, b) => ((a['payload'] as Map)['started_at'] as int).compareTo(
          (b['payload'] as Map)['started_at'] as int,
        ),
      );

  List<Map<String, dynamic>> visibleLogs(DateTime now) =>
      controller.ofKind('activityLogs').where((row) {
        final p = row['payload'] as Map;
        return (p['started_at'] as int) <= now.millisecondsSinceEpoch;
      }).toList()..sort(
        (a, b) => ((b['payload'] as Map)['started_at'] as int).compareTo(
          (a['payload'] as Map)['started_at'] as int,
        ),
      );

  ActivityLogSummaryData? activitySummary(Map log, {String? fallbackName}) {
    final activity = controller.rows['activities/${log['activity_id']}'];
    final definition = activity?['payload'] as Map?;
    final hasDefinition = activity?['deleted'] != true && definition != null;
    if (!hasDefinition && fallbackName == null) return null;
    return familyActivitySummary(
      log,
      definition: hasDefinition ? definition : null,
      occurrence: linkedOccurrence(log['id'] as int),
      fallbackName: fallbackName ?? '—',
    );
  }

  Map? linkedOccurrence(int activityLogId) => controller
      .ofKind('activityOccurrences')
      .map((row) => row['payload'] as Map)
      .where((row) => row['activity_log_id'] == activityLogId)
      .firstOrNull;

  String? dashboardActivityRequestLabel(BuildContext context, Map? occurrence) {
    if (occurrence == null) return null;
    const kind = 'activityOccurrences';
    final id = occurrence['id'] as int;
    return familyPlanRecordLabel(context, controller.plans, kind, id) ??
        (controller.monitored(kind, id)
            ? context.lang.familyPlanMonitoring
            : controller.locked(kind, id)
            ? context.lang.familyPlanPending
            : null);
  }

  Widget dashboardActivityTrailing(
    BuildContext context,
    ActivityLogSummaryData activity,
    DateTime now,
    Map? occurrence,
  ) {
    final lang = context.lang;
    final open = recordOpener(context, 'activityLogs', activity.id);
    final occurrenceId = occurrence?['id'] as int?;
    if (enabled &&
        activity.startedAt.isAfter(now) &&
        occurrenceId != null &&
        ['planned', 'pending'].contains(occurrence?['status'])) {
      final unlocked = !controller.locked('activityOccurrences', occurrenceId);
      final retry = familyPlanRetryForRecord(
        controller.plans,
        'activityOccurrences',
        occurrenceId,
        edit,
      );
      if (unlocked || retry != null) {
        final scope = FamilyAccessScope(controller);
        void editOccurrence(String operation) {
          final current =
              controller.rows['activityOccurrences/$occurrenceId']?['payload']
                  as Map?;
          if (!mounted ||
              !scope.isCurrent ||
              !enabled ||
              controller.locked('activityOccurrences', occurrenceId) ||
              !['planned', 'pending'].contains(current?['status'])) {
            return;
          }
          edit(
            operation,
            targetId: occurrenceId,
            initial: operation == 'moveActivity'
                ? {'startedAt': current?['started_at']}
                : null,
          );
        }

        return PopupMenuButton<VoidCallback>(
          onSelected: (action) => action(),
          itemBuilder: (context) => [
            PopupMenuItem(value: open, child: Text(lang.activityDetailsTitle)),
            if (retry != null)
              PopupMenuItem(
                value: () {
                  if (mounted && scope.isCurrent && enabled) retry();
                },
                child: Text(lang.familyPlanRetry),
              ),
            if (unlocked) ...[
              PopupMenuItem(
                value: () => editOccurrence('moveActivity'),
                child: Text(lang.activityScheduleMove),
              ),
              PopupMenuItem(
                value: () => editOccurrence('skipActivity'),
                child: Text(lang.activityScheduleNo),
              ),
            ],
          ],
        );
      }
    }
    return IconButton(
      tooltip: lang.activityDetailsTitle,
      icon: const Icon(Icons.open_in_new_rounded),
      onPressed: open,
    );
  }

  bool visibleRequest(Map<String, dynamic> plan) =>
      ![
        'createIngredient',
        'createActivity',
        'updateActivity',
        'createActivitySchedule',
        'updateActivitySchedule',
        'setActivityScheduleEnabled',
      ].contains(plan['type']) &&
      showFamilyPlanStatus(plan, controller.rows.values) &&
      (widget.view == FamilyPlanningView.meals
          ? (plan['type'] as String).endsWith('Meal')
          : widget.view == FamilyPlanningView.activities
          ? !(plan['type'] as String).endsWith('Meal')
          : widget.view != FamilyPlanningView.home ||
                ((plan['type'] as String).endsWith('Meal') &&
                    plan['status'] != 'applied'));
  bool get enabled =>
      controller.complete &&
      !controller.failed &&
      controller.source != null &&
      controller.uid != null &&
      controller.uid == controller.currentUid();

  VoidCallback? mealEditor(int id) {
    final scope = FamilyAccessScope(controller);
    bool canEdit() {
      final payload = controller.rows['meals/$id']?['payload'] as Map?;
      return mounted &&
          scope.isCurrent &&
          enabled &&
          !controller.locked('meals', id) &&
          payload?['status'] == 'planned' &&
          payload?['purpose'] == 'meal' &&
          !familyMealHasUnresolvedWeights(controller, id);
    }

    if (!ref.read(permissionsProvider).canEditMeal || !canEdit()) return null;
    return () {
      if (!ref.read(permissionsProvider).canEditMeal || !canEdit()) return;
      final payload = controller.rows['meals/$id']!['payload'] as Map;
      edit('updateMeal', targetId: id, initial: mealValues(payload));
    };
  }

  VoidCallback recordOpener(BuildContext context, String kind, int id) {
    final scope = FamilyAccessScope(controller);
    return () => FamilyRecordPage.open(
      context,
      controller,
      kind,
      id,
      scope: scope,
      editMeal: kind == 'meals' ? mealEditor(id) : null,
    );
  }

  Widget _buildPlannedActivityCard(
    BuildContext context,
    Map<String, dynamic> row, {
    required bool enabled,
  }) {
    const kind = 'activityOccurrences';
    final occurrence = row['payload'] as Map;
    final id = occurrence['id'] as int;
    final startedAt = occurrence['started_at'] as int;
    final definition =
        controller.rows['activities/${occurrence['activity_id']}'];
    final activity = definition?['deleted'] == true
        ? null
        : definition?['payload'] as Map?;
    final reschedule =
        controller.rows['activityOccurrenceReschedules/${row['id']}'];
    return FamilyPlannedActivityCard(
      startedAt: startedAt,
      originalStartedAt:
          (reschedule?['payload'] as Map?)?['original_started_at'] as int?,
      status: occurrence['status'] as String,
      recurring: occurrence['schedule_id'] != null,
      durationMinutes: occurrence['duration_minutes'] as int?,
      name: activity?['name'] as String? ?? context.lang.familyPlanActivity,
      monitoring: controller.monitored(kind, id),
      locked: controller.locked(kind, id),
      requestStatusLabel: familyPlanRecordLabel(
        context,
        controller.plans,
        kind,
        id,
      ),
      onRetry: enabled
          ? familyPlanRetryForRecord(controller.plans, kind, id, edit)
          : null,
      onConfirm: enabled ? () => edit('confirmActivity', targetId: id) : null,
      onSkip: enabled ? () => edit('skipActivity', targetId: id) : null,
      onMove: enabled
          ? () => edit(
              'moveActivity',
              targetId: id,
              initial: {'startedAt': startedAt},
            )
          : null,
    );
  }

  Widget _buildActiveMealCard(Meal meal, Map? payload) {
    final mealId = meal.id;
    final (:decision, :loading) = ref.watch(
      mealDecisionRemoteControllerProvider.select((inbox) {
        final uid = controller.currentUid();
        // While the first fetch for this account runs, the accepted answer
        // may simply not be known yet. An idle or failed inbox falls back.
        final loading =
            uid != null &&
            inbox.loading &&
            (inbox.accountUid != uid || !inbox.authoritative);
        if (uid == null || inbox.accountUid != uid) {
          return (decision: null, loading: loading);
        }
        final request = inbox.latestForMeal(mealId);
        if (request == null ||
            request.ownerUid != controller.owner ||
            request.sourceId != controller.source ||
            request.status != 'accepted') {
          return (decision: null, loading: loading);
        }
        return (decision: request.answer?.decision, loading: false);
      }),
    );
    final history = controller
        .ofKind('mealHistory')
        .map((row) => row['payload'] as Map)
        .where((row) => row['meal_id'] == mealId)
        .map((row) => row['status'])
        .whereType<String>();

    return FamilyActiveMealCard(
      name: meal.name,
      status: meal.status ?? 'waiting-for-bolus',
      plannedAt: meal.plannedAt,
      addOn: readMirroredAddOnProgress(payload?['add_on_progress']),
      treatmentSurplus: payload?['treatment_surplus'] == 1,
      now: DateTime.now(),
      decision: decision,
      decisionLoading: loading,
      history: history,
      monitoring: controller.monitored('meals', mealId),
      decisionAction: MealDecisionRemoteMealAction(mealId: mealId),
      onOpen: recordOpener(context, 'meals', mealId),
    );
  }

  Widget _buildPlannedMealCard(Meal meal) {
    const kind = 'meals';
    return FamilyPlannedMealCard(
      meal: meal,
      compact: homeLayout,
      decisionAction: MealDecisionRemoteMealAction(mealId: meal.id),
      onOpen: recordOpener(context, kind, meal.id),
      onRetry: enabled
          ? familyPlanRetryForRecord(
              controller.plans,
              kind,
              meal.id,
              edit,
              allow: ref.watch(permissionsProvider).canSubmitFamilyPlan,
            )
          : null,
      requestStatusLabel: familyPlanRecordLabel(
        context,
        controller.plans,
        kind,
        meal.id,
      ),
      monitoring: controller.monitored(kind, meal.id),
      locked: controller.locked(kind, meal.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(permissionsProvider);
    final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
    final config = ref.watch(remoteDatabaseConfigProvider);
    final typed = ref.watch(remoteDatabaseProvider(config))?.canPublish == true;
    final next = widget.view == FamilyPlanningView.meals
        ? ref.watch(familyMealHistorySessionProvider(uid))
        : widget.view == FamilyPlanningView.activities
        ? ref.watch(familyActivityHistorySessionProvider(uid))
        : typed && widget.view == FamilyPlanningView.ingredients
        ? ref.watch(familyIngredientCatalogSessionProvider(uid))
        : ref.watch(
            familyPlanningSessionProvider((
              uid: uid,
              home: widget.view == FamilyPlanningView.home,
              mealId: null,
              context: false,
            )),
          );
    if (!identical(_controller, next)) {
      _controller?.removeListener(changed);
      _controller = next..addListener(changed);
      _mealHistoryReader = familyMealHistoryReader(next);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_controller, next)) start();
      });
    }
    return _buildContent(context, ref, permissions);
  }

  Widget _buildContent(
    BuildContext context,
    WidgetRef ref,
    ApplicationPermissions permissions,
  ) {
    final refreshErrorNotice = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: AnalysisErrorNotice(
        message: context.lang.familyDataRefreshFailed,
        action: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
          ),
          onPressed: () {
            if (widget.view == FamilyPlanningView.home) {
              ref.invalidate(dashboardMealsProvider);
            }
            unawaited(controller.refresh());
          },
          icon: const Icon(Icons.refresh),
          label: Text(context.lang.commonRetry),
        ),
      ),
    );
    if ([
      FamilyPlanningView.meals,
      FamilyPlanningView.activities,
      FamilyPlanningView.ingredients,
      FamilyPlanningView.activityCatalog,
    ].contains(widget.view)) {
      final collection = SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (widget.headerBuilder != null)
              widget.headerBuilder!(
                controller.busy,
                controller.failed ||
                    controller.source != null && !cloudConnected,
                controller.complete,
              ),
            if (widget.header != null) widget.header!,
            if (controller.failed &&
                !controller.busy &&
                widget.headerBuilder == null)
              refreshErrorNotice,
            if (!widget.embedded)
              Wrap(
                spacing: 8,
                children: [
                  if (permissions.canCreateMeal)
                    OutlinedButton.icon(
                      onPressed: enabled ? () => edit('createMeal') : null,
                      icon: const Icon(Icons.restaurant_outlined),
                      label: Text(context.lang.familyPlanMeal),
                    ),
                  if (permissions.canPlanActivity)
                    OutlinedButton.icon(
                      onPressed: enabled ? () => edit('planActivity') : null,
                      icon: const Icon(Icons.directions_run),
                      label: Text(context.lang.familyPlanActivity),
                    ),
                ],
              ),
            Expanded(
              child:
                  controller.source == null &&
                      !controller.busy &&
                      !controller.failed
                  ? Center(child: Text(context.lang.familyPlanWaitingForChild))
                  : ProviderScope(
                      key: ObjectKey(controller),
                      overrides: [
                        mealHistoryReaderProvider.overrideWithValue(
                          _mealHistoryReader,
                        ),
                      ],
                      child: FamilyCollectionsBody(
                        key: controller.pagedMealHistory
                            ? ObjectKey(controller)
                            : ValueKey((
                                controller.uid,
                                controller.owner,
                                controller.source,
                              )),
                        family: controller,
                        view: widget.view,
                        enabled: enabled,
                        edit: edit,
                        mealValues: mealValues,
                      ),
                    ),
            ),
          ],
        ),
      );
      return widget.embedded
          ? collection
          : Scaffold(
              appBar: AppBar(title: Text(context.lang.familyPlanTitle)),
              body: collection,
            );
    }
    final home = widget.view == FamilyPlanningView.home;
    final logs = home
        ? controller.ofKind('activityLogs').map((row) => row['payload'] as Map)
        : const <Map>[];
    final pending =
        logs
            .where((log) => log['ended_at'] == null)
            .map(activitySummary)
            .nonNulls
            .toList()
          ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final now = home
        ? ref.watch(
            dashboardActivityClockProvider(pending.firstOrNull?.startedAt),
          )
        : clock.now();
    final completed =
        logs
            .where(
              (log) =>
                  log['ended_at'] != null &&
                  log['summarized_at'] == null &&
                  log['summary_dismissed_at'] == null,
            )
            .map(activitySummary)
            .nonNulls
            .toList()
          ..sort((a, b) => b.endedAt!.compareTo(a.endedAt!));
    final target = home
        ? ref.watch(caregiverVisibleStateProvider).snapshot?.temporaryTarget
        : null;
    final status = const BuildDashboardStatusUseCase()(
      now: now,
      pendingActivity: pending.firstOrNull,
      completedActivities: completed,
      target:
          target != null &&
              target.targetBottom > 0 &&
              target.targetTop >= target.targetBottom
          ? target
          : null,
    );
    final activity = status.activity;
    final occurrence = activity == null ? null : linkedOccurrence(activity.id);
    final occurrences = visibleOccurrences(now, activity?.id);
    final historyLogs = home
        ? const <Map<String, dynamic>>[]
        : visibleLogs(now);

    final meals = showMeals && !homeLayout
        ? familyPlanningMeals(
            controller.rows.values,
            dashboardDay: home ? now : null,
            newestFirst: widget.view == FamilyPlanningView.meals,
          )
        : const <Meal>[];
    final scope = FamilyAccessScope(controller);
    const role = ApplicationDeviceMode.caregiver;
    final dashboardMeals = homeLayout && scope.isCurrent
        ? ref.watch(
            dashboardMealsViewProvider((role: role, blockingMeal: null)),
          )
        : null;
    final sections =
        dashboardMeals?.value ??
        ref.watch(dashboardControllerProvider(role)).meals(const []);
    Map<String, dynamic>? mealRow(Meal meal) =>
        controller.rows['meals/${meal.id}'];
    final config = ref.watch(remoteDatabaseConfigProvider);
    final published =
        homeLayout &&
        ref.watch(remoteDatabaseProvider(config))?.canPublish == true;
    final activeMealCards = {
      for (final meal in sections.active)
        if (published || mealRow(meal) != null)
          meal.id: _buildActiveMealCard(
            meal,
            mealRow(meal)?['payload'] as Map?,
          ),
    };
    final plannedMealCards = {
      for (final meal in [
        ...sections.toSummarize,
        for (final group in sections.planned) ...group.meals,
      ])
        if (published || mealRow(meal) != null)
          meal.id: _buildPlannedMealCard(meal),
    };

    final loadingPlannedMeals =
        homeLayout &&
        sections.active.isEmpty &&
        sections.toSummarize.isEmpty &&
        sections.planned.isEmpty &&
        (dashboardMeals?.isLoading == true ||
            controller.busy && !controller.complete);

    final cards = <Widget>[
      if (dashboardMeals?.hasError == true && !controller.failed)
        refreshErrorNotice,
      if (widget.headerBuilder != null)
        widget.headerBuilder!(
          controller.busy,
          controller.failed || controller.source != null && !cloudConnected,
          controller.complete,
        ),
      if (widget.header != null) widget.header!,
      if (!widget.embedded) Text(context.lang.familyPlanPendingExplanation),
      if (controller.busy &&
          controller.rows.isEmpty &&
          widget.headerBuilder == null)
        const Center(child: CircularProgressIndicator()),
      if (controller.failed && !controller.busy && widget.headerBuilder == null)
        refreshErrorNotice,
      if (!controller.busy && !controller.failed && controller.source == null)
        Text(context.lang.familyPlanWaitingForChild),
      if (!homeLayout) const SizedBox(height: 16),
      if (!widget.embedded)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (permissions.canCreateMeal)
              FilledButton.icon(
                onPressed: enabled ? () => edit('createMeal') : null,
                icon: const Icon(Icons.restaurant_outlined),
                label: Text(context.lang.familyPlanMeal),
              ),
            if (permissions.canPlanActivity)
              OutlinedButton.icon(
                onPressed: enabled ? () => edit('planActivity') : null,
                icon: const Icon(Icons.directions_run),
                label: Text(context.lang.familyPlanActivity),
              ),
          ],
        ),
      if (home)
        DashboardStatusCards(
          status: status,
          permissions: permissions,
          activityRequestLabel:
              activity != null && activity.startedAt.isAfter(now)
              ? dashboardActivityRequestLabel(context, occurrence)
              : null,
          activityTrailing: activity == null
              ? null
              : dashboardActivityTrailing(context, activity, now, occurrence),
        ),
      if (homeLayout) ...[
        const SizedBox(height: 8),
        DashboardMealSections(
          now: now,
          model: sections,
          activeCard: (meal) => activeMealCards[meal.id],
          summaryCard: (meal) => plannedMealCards[meal.id],
          plannedCard: (meal) => plannedMealCards[meal.id],
          loading: loadingPlannedMeals ? const MealScheduleLoadingTile() : null,
        ),
      ] else if (meals.isNotEmpty) ...[
        const SizedBox(height: 16),
        if (!home)
          Text(
            context.lang.familySyncMeals,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        for (final meal in meals) _buildPlannedMealCard(meal),
      ],
      if (showActivities &&
          (occurrences.isNotEmpty || historyLogs.isNotEmpty)) ...[
        const SizedBox(height: 16),
        Text(
          context.lang.familySyncActivityOccurrences,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        for (final row in occurrences)
          DashboardCardPadding(
            enabled: homeLayout,
            child: _buildPlannedActivityCard(context, row, enabled: enabled),
          ),
        for (final row in historyLogs)
          DashboardCardPadding(
            enabled: homeLayout,
            child: FamilyActivityLogCard(
              onOpen: recordOpener(
                context,
                'activityLogs',
                (row['payload'] as Map)['id'] as int,
              ),
              activity: activitySummary(
                row['payload'] as Map,
                fallbackName: context.lang.familyPlanActivity,
              )!,
            ),
          ),
      ],
      if (showRequests && controller.plans.any(visibleRequest)) ...[
        if (!homeLayout) const SizedBox(height: 16),
        for (final plan in controller.plans.where(visibleRequest))
          DashboardCardPadding(
            enabled: homeLayout,
            child: FamilyPlanStatusCard(
              plan: plan,
              onRetry:
                  enabled &&
                      permissions.canSubmitFamilyPlan(plan['type'] as String)
                  ? () => edit(
                      plan['type'] as String,
                      targetId: plan['targetId'] as int?,
                      initial: Map<String, dynamic>.from(plan['values'] as Map),
                    )
                  : null,
            ),
          ),
      ],
    ];
    Future<void> refresh() async => controller.refresh();
    final content = SafeArea(
      bottom: !widget.embedded,
      child: homeLayout
          ? DashboardHomeView(onRefresh: refresh, children: cards)
          : RefreshIndicator(
              onRefresh: refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  widget.embedded
                      ? 112 + MediaQuery.paddingOf(context).bottom
                      : 16,
                ),
                children: cards,
              ),
            ),
    );
    return widget.embedded
        ? content
        : Scaffold(
            appBar: AppBar(title: Text(context.lang.familyPlanTitle)),
            body: content,
          );
  }
}
