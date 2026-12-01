import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart' show HookConsumerWidget;

import '../../../core/data_sources/firestore/firestore_activity_catalog_reader.dart';
import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../../core/domain/activity_catalog_reader.dart';
import '../../../core/domain/model/activity.dart';
import '../../../features/activity/presentation/widgets/activity_definition_sheet.dart';
import '../../../features/activity/presentation/widgets/activity_list.dart';
import '../../../features/ingredients/presentation/widgets/ingredient_list.dart';
import '../../app_mode/application_permissions.dart';
import '../../l10n/language.dart';
import '../../presentation/collections/controllers/activities_controller.dart';
import '../../presentation/collections/controllers/activity_history_provider.dart';
import '../../presentation/collections/controllers/ingredients_controller.dart';
import '../../presentation/collections/models/collection_state.dart';
import '../../presentation/collections/views/activity_history.dart';
import '../../presentation/collections/views/collection_section.dart';
import '../../presentation/collections/views/meal_history_view.dart';
import '../family_access_scope.dart';
import '../family_activity_history_reader.dart';
import '../family_catalog_reader.dart';
import '../family_plan_record_kind.dart';
import '../family_planning_controller.dart';
import '../family_planning_view.dart';
import '../family_published_ingredient_catalog_provider.dart';
import '../remote_database_provider.dart';
import 'family_activity_catalog_plan_card.dart';
import 'family_activity_catalog_scope.dart';
import 'family_ingredient_catalog_section.dart';
import 'family_plan_status_card.dart';
import 'family_record_page.dart';
import 'family_scope_guard.dart';
import 'family_upcoming_activities.dart';

typedef FamilyPlanEditor =
    Future<void> Function(
      String type, {
      int? targetId,
      Map<String, dynamic>? initial,
    });

final _publishedActivityCatalogReaderProvider = StreamProvider.autoDispose
    .family<
      FirestoreActivityCatalogReader?,
      ({
        FamilyPlanningController family,
        String child,
        String source,
        String uid,
      })
    >((ref, selection) async* {
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      if (remote == null || !remote.canPublish) {
        throw StateError('Published activity catalog unavailable');
      }
      final scope = FamilyAccessScope(selection.family);
      bool isCurrent() =>
          scope.isCurrent &&
          scope.uid == selection.uid &&
          remote.currentUid() == selection.uid &&
          scope.owner == selection.child &&
          scope.source == selection.source;
      final firestore = remote.firestore;
      final familyId = await readFamilyEntryScope(firestore, selection.uid);
      final grants = familyPublicationGrant(
        firestore,
        familyId,
        selection.source,
      ).snapshots(includeMetadataChanges: true);
      int? activeRevision;
      var initialized = false;
      Object? activeGrant;
      ref.onDispose(() => activeGrant = null);
      await for (final grant in grants) {
        if (!isCurrent()) throw StateError('Activity catalog scope changed');
        if (grant.metadata.isFromCache || grant.metadata.hasPendingWrites) {
          continue;
        }
        final data = grant.data();
        final revision = data?['enabled'] == true
            ? data!['consentRevision']
            : null;
        final nextRevision = revision is int && revision > 0 ? revision : null;
        if (initialized && nextRevision == activeRevision) continue;
        initialized = true;
        activeRevision = nextRevision;
        final grantIdentity = Object();
        activeGrant = grantIdentity;
        yield nextRevision == null
            ? null
            : FirestoreActivityCatalogReader.published(
                firestore,
                familyId: familyId,
                source: selection.source,
                consentRevision: nextRevision,
                isCurrentScope: () =>
                    isCurrent() && identical(grantIdentity, activeGrant),
              );
      }
    });

final _publishedActivityCatalogPageProvider = StreamProvider.autoDispose
    .family<
      FirestoreActivityCatalogPage,
      ({FirestoreActivityCatalogReader reader, ({String name, int id})? after})
    >(
      (ref, page) => page.reader.watchPage(
        limit: ActivityCatalogReader.maxPageSize,
        after: page.after,
      ),
    );

/// Family bindings only; all four collections use the same views as local mode.
class FamilyCollectionsBody extends HookConsumerWidget {
  const FamilyCollectionsBody({
    super.key,
    required this.family,
    required this.view,
    required this.enabled,
    required this.edit,
    required this.mealValues,
  });
  final FamilyPlanningController family;
  final FamilyPlanningView view;
  final bool enabled;
  final FamilyPlanEditor edit;
  final Map<String, dynamic> Function(Map) mealValues;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(permissionsProvider);
    final access = FamilyAccessScope(family);
    final activityPages = useState(1);
    final rows = family.rows.values.toList();
    final loading = family.busy && rows.isEmpty;
    void openMeal(int id) => FamilyRecordPage.open(
      context,
      family,
      'meals',
      id,
      scope: access,
      editMeal: permissions.canEditMeal
          ? () {
              final payload = family.rows['meals/$id']?['payload'] as Map?;
              if (payload != null && enabled && !family.locked('meals', id)) {
                edit(
                  'updateMeal',
                  targetId: id,
                  initial: family.pagedMealHistory ? null : mealValues(payload),
                );
              }
            }
          : null,
    );
    if (view == FamilyPlanningView.ingredients) {
      final config = ref.watch(remoteDatabaseConfigProvider);
      final typed =
          ref.watch(remoteDatabaseProvider(config))?.canPublish == true;
      final provider = typed && access.isCurrent
          ? familyPublishedIngredientCatalogProvider((
              uid: access.uid!,
              child: access.owner!,
              source: access.source!,
            ))
          : null;
      final published = provider == null ? null : ref.watch(provider);
      final catalogRows = typed
          ? published?.asData?.value ?? const <Map<String, dynamic>>[]
          : rows;
      return CollectionSection(
        action: FamilyIngredientCatalogSection(
          rows: catalogRows,
          searchOnly: true,
          family: family,
          enabled: enabled,
        ),
        child: IngredientList(
          key: ValueKey((access.owner, access.source)),
          readCatalog: (query) => IngredientsController(
            state: CollectionState(
              items: familyIngredientCatalog(catalogRows, query: query),
              loading: loading || published?.isLoading == true,
              failed: family.failed || published?.hasError == true,
            ),
            onRetry: () {
              if (provider != null) ref.invalidate(provider);
              family.refresh();
            },
            open: (item) => FamilyRecordPage.open(
              context,
              family,
              'ingredients',
              item.id,
              scope: access,
            ),
          ),
        ),
      );
    }
    if (view == FamilyPlanningView.activityCatalog) {
      final config = ref.watch(remoteDatabaseConfigProvider);
      final typed =
          ref.watch(remoteDatabaseProvider(config))?.canPublish == true;
      final selection = access.isCurrent
          ? (
              family: family,
              child: access.owner!,
              source: access.source!,
              uid: access.uid!,
            )
          : null;
      final readerProvider = typed && selection != null
          ? _publishedActivityCatalogReaderProvider(selection)
          : null;
      final catalogReader = readerProvider == null
          ? null
          : ref.watch(readerProvider);
      final reader = catalogReader?.asData?.value;
      final published = <Activity>[];
      ({String name, int id})? after;
      var loadingPage = false;
      var pageFailed = false;
      for (var i = 0; reader != null && i < activityPages.value; i++) {
        final page = ref.watch(
          _publishedActivityCatalogPageProvider((reader: reader, after: after)),
        );
        loadingPage = page.isLoading;
        pageFailed = page.hasError;
        final data = page.asData?.value;
        if (data == null) break;
        published.addAll(data.items);
        after = data.next;
        if (after == null) break;
      }
      return CollectionSection(
        action: permissions.canCreateActivity
            ? FamilyActivityCatalogScope(
                scope: access,
                compact: true,
                child: Builder(
                  builder: (context) => CollectionCreateAction(
                    label: context.lang.activityCreateTitle,
                    onCreate: enabled
                        ? () => showActivityDefinitionSheet(context)
                        : null,
                  ),
                ),
              )
            : null,
        child: ActivityList(
          header: [
            for (final plan in family.plans.where(
              (p) =>
                  isActivityCatalogPlan(p) &&
                  ['pending', 'rejected'].contains(p['status']),
            ))
              FamilyActivityCatalogPlanCard(scope: access, plan: plan),
          ],
          catalog: ActivitiesController(
            state: CollectionState(
              items: typed ? published : familyActivityCatalog(rows),
              loading: typed
                  ? (catalogReader?.isLoading ?? loading) ||
                        loadingPage && published.isEmpty
                  : loading,
              loadingMore: loadingPage && published.isNotEmpty,
              hasMore: typed && after != null && !loadingPage && !pageFailed,
              failed:
                  family.failed ||
                  catalogReader?.hasError == true ||
                  (catalogReader?.asData != null && reader == null) ||
                  pageFailed,
            ),
            onLoadMore: typed ? () => activityPages.value++ : null,
            onRetry: () {
              if (typed && selection != null) {
                ref.invalidate(
                  _publishedActivityCatalogReaderProvider(selection),
                );
              }
              family.refresh();
            },
            open: (item) => FamilyRecordPage.open(
              context,
              family,
              'activities',
              item.id,
              scope: access,
              readActivityCatalog: readerProvider == null
                  ? null
                  : (ref) => ref.watch(readerProvider),
            ),
          ),
        ),
      );
    }
    if (view == FamilyPlanningView.meals) {
      return MealHistoryView(
        onFilterChanged: (request) =>
            family.setMealHistoryFilter(request.filter.query, request.category),
        status:
            family.pagedMealHistory && !family.historyReady && rows.isNotEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(context.lang.familySyncDownloading),
              )
            : null,
        allowManualLoadMore: family.pagedMealHistory,
        statusLabelFor: (context, meal) =>
            familyPlanRecordLabel(context, family.plans, 'meals', meal.id),
        retryFor: (meal) => enabled
            ? familyPlanRetryForRecord(
                family.plans,
                'meals',
                meal.id,
                edit,
                allow: permissions.canSubmitFamilyPlan,
              )
            : null,
        header: [
          for (final plan in family.plans.where(
            (p) =>
                (p['type'] as String).endsWith('Meal') &&
                showFamilyPlanStatus(p, rows),
          ))
            FamilyPlanStatusCard(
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
        ],
        open: (item) => openMeal(item.id),
      );
    }
    return ProviderScope(
      overrides: [
        activityHistoryReaderProvider.overrideWithValue(
          familyActivityHistoryReader(family),
        ),
      ],
      child: ActivityHistory(
        routeGuard: (child) => FamilyScopeGuard(scope: access, child: child),
        upcoming: (_) => FamilyUpcomingActivities(scope: access, edit: edit),
        open: (item) => FamilyRecordPage.open(
          context,
          family,
          'activityLogs',
          item.id,
          scope: access,
        ),
        header: [
          for (final plan in family.plans.where(
            (p) =>
                !(p['type'] as String).endsWith('Meal') &&
                !isUpcomingFamilyActivityPlan(p) &&
                !isIngredientCatalogPlan(p) &&
                ![
                  'createActivity',
                  'updateActivity',
                  'createActivitySchedule',
                  'updateActivitySchedule',
                  'setActivityScheduleEnabled',
                ].contains(p['type']) &&
                showFamilyPlanStatus(p, rows),
          ))
            FamilyPlanStatusCard(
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
        ],
      ),
    );
  }
}
