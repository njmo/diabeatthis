import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_activity_catalog_reader.dart';
import '../../../features/activity/data/domain/use_cases/load_activity_log_analysis_use_case.dart';
import '../../../features/activity/data/drafts/activity_draft.dart';
import '../../../features/activity/data/models/activity_log_analysis_data.dart';
import '../../../features/activity/presentation/widgets/activity_definition_sheet.dart';
import '../../../features/activity/presentation/widgets/activity_log_body.dart';
import '../../../features/meals/data/domain/use_cases/analyze_meal_use_case.dart';
import '../../../features/meals/data/models/meal_analysis_data.dart';
import '../../../features/meals/presentation/screens/meal_page_body.dart';
import '../../app_mode/application_device_mode.dart';
import '../../app_mode/application_permissions.dart';
import '../../auth/google_authentication_providers.dart';
import '../../l10n/language.dart';
import '../../presentation/collections/controllers/activity_history_provider.dart';
import '../../presentation/collections/views/activity_history.dart';
import '../../presentation/details/activity_definition_view.dart';
import '../../presentation/details/activity_history_statistics.dart';
import '../../presentation/details/activity_log_preview_controller.dart';
import '../../presentation/details/ingredient_details_view.dart';
import '../../presentation/details/ingredient_preview_controller.dart';
import '../../presentation/details/meal_preview_controller.dart';
import '../../presentation/details/nightscout_record_history.dart';
import '../../routing/owned_route_registry.dart';
import '../../widgets/application_backdrop.dart';
import '../family_access_scope.dart';
import '../family_activity_history_reader.dart';
import '../family_catalog_reader.dart';
import '../family_planning_controller.dart';
import '../family_planning_session_provider.dart';
import '../remote_database_provider.dart';
import 'family_activity_catalog_scope.dart';
import 'family_activity_schedules.dart';
import 'family_scope_guard.dart';
import 'family_recorded_meal_history.dart';
import 'models/family_activity_log_details.dart';
import 'models/family_ingredient_details.dart';
import 'models/family_meal_details.dart';

final _activityDetailsProvider = StreamProvider.autoDispose
    .family<
      PublishedActivity?,
      ({FirestoreActivityCatalogReader reader, int id})
    >((ref, target) => target.reader.watchPublishedActivity(target.id));

/// Keeps an open preview bound to the same authenticated family/source as its list.
class FamilyRecordPage extends ConsumerWidget {
  FamilyRecordPage({
    super.key,
    required this.family,
    required this.kind,
    required this.id,
    this.editMeal,
    this.readActivityCatalog,
  }) : recordScope = FamilyAccessScope(family),
       owner = family.owner,
       source = family.source,
       uid = family.uid;
  final FamilyPlanningController family;
  final FamilyAccessScope recordScope;
  final String kind;
  final int id;
  final String? owner;
  final String? source;
  final String? uid;
  final VoidCallback? editMeal;
  final AsyncValue<FirestoreActivityCatalogReader?> Function(WidgetRef)?
  readActivityCatalog;

  static Future<void> open(
    BuildContext context,
    FamilyPlanningController family,
    String kind,
    int id, {
    VoidCallback? editMeal,
    FamilyAccessScope? scope,
    Object? routeOwner,
    AsyncValue<FirestoreActivityCatalogReader?> Function(WidgetRef)?
    readActivityCatalog,
  }) {
    final pinned = scope ?? FamilyAccessScope(family);
    if (!pinned.isCurrent ||
        (!family.complete && readActivityCatalog == null)) {
      return Future<void>.value();
    }
    final view = family.view?.call();
    final requiresDetail =
        kind == 'meals' &&
        (family.pagedMealHistory ||
            (view != null &&
                (view['view'] != 'meal' ||
                    view['mealId'] != id ||
                    view['context'] == true)));
    if (kind == 'ingredients' &&
        (view?['view'] != 'ingredient' || view?['ingredientId'] != id)) {
      final container = ProviderScope.containerOf(context, listen: false);
      final config = container.read(remoteDatabaseConfigProvider);
      if (container.read(remoteDatabaseProvider(config))?.canPublish == true) {
        return _openScoped(
          context,
          pinned,
          kind,
          id,
          editMeal,
          routeOwner,
          publishedIngredient: true,
        );
      }
    }
    if (readActivityCatalog == null &&
        (requiresDetail || view?['view'] == 'home')) {
      return _openScoped(context, pinned, kind, id, editMeal, routeOwner);
    }
    final page = FamilyRecordPage(
      family: family,
      kind: kind,
      id: id,
      editMeal: editMeal,
      readActivityCatalog: readActivityCatalog,
    );
    final route = MaterialPageRoute<void>(
      builder: (_) => kind == 'meals' ? ApplicationBackdrop(child: page) : page,
    );
    final owner = routeOwner ?? family;
    OwnedRouteRegistry.register(owner, route);
    return Navigator.of(context)
        .push<void>(route)
        .whenComplete(() => OwnedRouteRegistry.unregister(owner, route));
  }

  static Future<void> _openScoped(
    BuildContext context,
    FamilyAccessScope original,
    String kind,
    int id,
    VoidCallback? editMeal,
    Object? routeOwner, {
    bool publishedIngredient = false,
  }) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final provider = publishedIngredient
        ? familyIngredientDetailSessionProvider((
            uid: original.uid,
            ingredientId: id,
          ))
        : kind == 'activityLogs' || kind == 'activities'
        ? familyActivityHistorySessionProvider(original.uid)
        : familyPlanningSessionProvider((
            uid: original.uid,
            home: false,
            mealId: kind == 'meals' ? id : null,
            context: false,
          ));
    final listener = container.listen(provider, (_, _) {});
    try {
      final family = listener.read();
      await family.refreshAndWait();
      if (!context.mounted || !original.isCurrent) return;
      final scope = FamilyAccessScope(family);
      if (!family.complete ||
          !scope.isCurrent ||
          scope.owner != original.owner ||
          scope.source != original.source) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(context.lang.familyDataRefreshFailed)),
        );
        return;
      }
      await open(
        context,
        family,
        kind,
        id,
        editMeal: editMeal,
        scope: scope,
        routeOwner: routeOwner,
      );
    } finally {
      listener.close();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(googleAccountProvider);
    final permissions = ref.watch(permissionsProvider);
    final publishedCatalog = readActivityCatalog?.call(ref);
    final reader = publishedCatalog?.asData?.value;
    final activityState = reader == null
        ? null
        : ref.watch(_activityDetailsProvider((reader: reader, id: id)));
    final catalogActivity = activityState?.asData?.value;
    final publishedActivityHistory = reader == null
        ? (family.usesTypedRecords && family.activityHistory ? family : null)
        : ref.watch(familyActivityHistorySessionProvider(uid));
    return FamilyScopeGuard(
      scope: recordScope,
      child: ListenableBuilder(
        listenable: family,
        builder: (context, _) {
          final valid =
              !family.disposed &&
              !family.failed &&
              family.uid == uid &&
              family.currentUid() == uid &&
              uid != null &&
              family.owner == owner &&
              family.source == source &&
              source != null;
          final rows = valid && family.complete
              ? family.rows.values.toList()
              : <Map<String, dynamic>>[];
          final record = rows
              .where(
                (r) =>
                    r['kind'] == kind &&
                    r['id'] == '$id' &&
                    r['deleted'] != true,
              )
              .firstOrNull;
          final activity = kind != 'activities' || !valid
              ? null
              : publishedCatalog == null
              ? familyActivityCatalog(rows).where((a) => a.id == id).firstOrNull
              : catalogActivity?.activity;
          final mirrorId = record?['mirrorId'];
          final token = record?['changeToken'];
          final publishedActivity =
              catalogActivity ??
              (family.usesTypedRecords &&
                      activity != null &&
                      mirrorId is String &&
                      token is String
                  ? (activity: activity, mirrorId: mirrorId, changeToken: token)
                  : null);
          final canEditActivityRecord =
              family.usesTypedRecords || publishedCatalog != null
              ? publishedActivity?.changeToken != null
              : record != null && family.complete;
          Widget? body;
          if (record != null || activity != null) {
            if (kind == 'meals') {
              final state = FamilyMealDetails(rows).build(
                id,
                context.lang.mealPortionLabel,
                includePlannedPreview: true,
              );
              if (state != null) {
                Widget mealBody({MealAnalysisData? analysis}) =>
                    MealPageBody.controlled(
                      controller: MealPreviewController(
                        analysis == null
                            ? state
                            : state.copyWith(analysis: analysis),
                        showAnalysis: analysis != null,
                        onOpenIngredient: (ingredientId) =>
                            FamilyRecordPage.open(
                              context,
                              family,
                              'ingredients',
                              ingredientId,
                              scope: recordScope,
                            ),
                      ),
                    );
                body = !state.details.meal.isEaten
                    ? mealBody()
                    : NightscoutRecordHistory<MealAnalysisData>(
                        key: ValueKey((uid, owner, source, kind, id)),
                        recordKey: (
                          id,
                          state.details.analysisTime,
                          state.details.observationWindow,
                          state.details.meal.status,
                        ),
                        load: (ref, history) => ref
                            .read(analyzeMealUseCaseProvider)
                            .call(
                              state.details,
                              history: history,
                              includeLocalContext: false,
                            ),
                        fallback: mealBody(),
                        showLoadingWithFallback: false,
                        showFallbackOnEmpty: true,
                        builder: (data) => mealBody(analysis: data),
                      );
              }
              if (body != null) {
                body = Column(
                  children: [
                    FamilyRecordedMealHistory(
                      key: ValueKey((uid, owner, source, id)),
                      mealId: id,
                      rows: rows,
                    ),
                    Expanded(child: body),
                  ],
                );
              }
            } else if (kind == 'activityLogs') {
              final state = familyActivityLogDetails(rows, id);
              if (state != null) {
                final onOpenActivity =
                    rows.any(
                      (row) =>
                          row['kind'] == 'activities' &&
                          row['deleted'] != true &&
                          row['id'] == '${state.data.activityId}',
                    )
                    ? () => open(
                        context,
                        family,
                        'activities',
                        state.data.activityId,
                        scope: recordScope,
                      )
                    : null;
                body = state.data.endedAt == null
                    ? ActivityLogBody.controlled(
                        controller: ActivityLogPreviewController(
                          state,
                          onOpenActivity: onOpenActivity,
                        ),
                        onTimestampSelected: (_) {},
                      )
                    : NightscoutRecordHistory<ActivityLogAnalysisData>(
                        key: ValueKey((uid, owner, source, kind, id)),
                        recordKey: (
                          id,
                          state.data.startedAt,
                          state.data.endedAt,
                        ),
                        fallback: ActivityLogBody.controlled(
                          controller: ActivityLogPreviewController(
                            state,
                            onOpenActivity: onOpenActivity,
                          ),
                          onTimestampSelected: (_) {},
                        ),
                        load: (ref, history) => ref
                            .read(loadActivityLogAnalysisUseCaseProvider)
                            .call(
                              state.data,
                              history: history,
                              includeContext: true,
                              includeLocalContext: false,
                            ),
                        builder: (data) => ActivityHistoryStatistics(
                          state: state,
                          data: data,
                          onOpenActivity: onOpenActivity,
                        ),
                      );
              }
            } else if (kind == 'activities') {
              if (activity != null) {
                final history = publishedActivityHistory ?? family;
                body = ActivityDefinitionView(
                  activity: activity,
                  plans: FamilyActivitySchedules(
                    scope: recordScope,
                    activity: activity,
                    publishedHistory: publishedActivityHistory,
                  ),
                  logs: ProviderScope(
                    overrides: [
                      activityHistoryReaderProvider.overrideWithValue(
                        familyActivityHistoryReader(
                          history,
                          isCurrent: () => recordScope.matches(history),
                        ),
                      ),
                    ],
                    child: ActivityHistory(
                      activityId: id,
                      open: (log) => open(
                        context,
                        history,
                        'activityLogs',
                        log.id,
                        scope: recordScope,
                      ),
                    ),
                  ),
                );
              }
            } else if (kind == 'ingredients') {
              final data = FamilyIngredientDetails(rows).build(id);
              if (data != null) {
                body = IngredientDetailsView(
                  controller: IngredientPreviewController(
                    data,
                    role: ApplicationDeviceMode.caregiver,
                    mirrorId: record?['mirrorId'] as String?,
                    showConfidence: data.origin != null,
                    onOpenMeal: (mealId) => open(
                      context,
                      family,
                      'meals',
                      mealId,
                      scope: recordScope,
                    ),
                  ),
                );
              }
            }
          }
          final payload = record?['payload'] as Map?;
          final canEdit =
              permissions.canEditMeal &&
              valid &&
              kind == 'meals' &&
              family.complete &&
              !family.locked('meals', id) &&
              payload?['status'] == 'planned' &&
              payload?['purpose'] == 'meal' &&
              rows
                  .where(
                    (r) =>
                        r['kind'] == 'mealIngredients' &&
                        r['deleted'] != true &&
                        (r['payload'] as Map)['meal_id'] == id,
                  )
                  .every(
                    (r) =>
                        (r['payload'] as Map)['grams_per_portion_used'] != null,
                  );
          return Scaffold(
            appBar: AppBar(
              title: Text(
                kind == 'meals'
                    ? context.lang.mealReviewPageTitle
                    : kind == 'ingredients'
                    ? (payload?['is_reference'] == 1
                          ? context.lang.ingredientReferenceBadge
                          : context.lang.ingredientDetailsTitle)
                    : kind == 'activities'
                    ? context.lang.activityTitle
                    : context.lang.activityLogTitle,
              ),
              actions: [
                if (kind == 'activities' &&
                    activity != null &&
                    permissions.canEditActivity &&
                    canEditActivityRecord &&
                    !family.locked('activities', id))
                  FamilyActivityCatalogScope(
                    scope: recordScope,
                    editTarget: publishedActivity,
                    child: Builder(
                      builder: (context) => IconButton(
                        tooltip: context.lang.activityEditTooltip,
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () {
                          if (!ref.read(permissionsProvider).canEditActivity ||
                              !recordScope.isCurrent ||
                              !canEditActivityRecord ||
                              family.locked('activities', id)) {
                            return;
                          }
                          showActivityDefinitionSheet(
                            context,
                            initialDraft: ActivityDraft.existing(
                              id: id,
                              name: activity.name,
                              percentagePre: activity.percentagePre,
                              percentagePost: activity.percentagePost,
                              durationMinutes: activity.durationMinutes,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                if (canEdit && editMeal != null)
                  IconButton(
                    tooltip: context.lang.familyPlanEdit,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () {
                      if (recordScope.isCurrent && family.complete) editMeal!();
                    },
                  ),
              ],
            ),
            body:
                body ??
                (publishedCatalog?.isLoading == true ||
                        activityState?.isLoading == true
                    ? const Center(child: CircularProgressIndicator())
                    : Center(
                        child: Text(
                          publishedCatalog?.hasError == true ||
                                  (publishedCatalog != null &&
                                      reader == null) ||
                                  activityState?.hasError == true
                              ? context.lang.familyPlanFailed
                              : activityState != null
                              ? context.lang.activityNotFound
                              : valid
                              ? context.lang.familyPlanWaitingForChild
                              : context.lang.familyPlanFailed,
                        ),
                      )),
          );
        },
      ),
    );
  }
}
