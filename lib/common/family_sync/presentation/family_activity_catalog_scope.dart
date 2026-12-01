import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_activity_catalog_reader.dart';
import '../../planning/activity_catalog_repository.dart';
import '../../routing/form_route_guard.dart';
import '../create_caregiver_ingredient_use_case.dart';
import '../family_access_scope.dart';
import '../family_planning_controller.dart';
import '../firebase_activity_catalog_repository.dart';
import '../remote_database_provider.dart';
import 'family_scope_guard.dart';

class FamilyActivityCatalogScope extends HookConsumerWidget {
  const FamilyActivityCatalogScope({
    super.key,
    required this.scope,
    required this.child,
    this.compact = false,
    this.editTarget,
    this.scheduleHistory,
  });
  final FamilyAccessScope scope;
  final Widget child;
  final bool compact;
  final PublishedActivity? editTarget;
  final FamilyPlanningController? scheduleHistory;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(remoteDatabaseConfigProvider);
    final typed = ref.watch(remoteDatabaseProvider(config))?.canPublish == true;
    final repository = useMemoized(() {
      Future<int> create(
        Map<String, Object?> values, {
        bool schedule = false,
      }) async {
        scope.requireCurrent(complete: false);
        final provider = caregiverIngredientCreatorProvider((
          uid: scope.uid!,
          child: scope.owner!,
          source: scope.source!,
        ));
        final listener = ref.listenManual(provider, (_, _) {});
        try {
          final writer = await ref.read(provider.future);
          if (writer == null) {
            throw StateError('Activity creation unavailable');
          }
          return await (schedule
              ? writer.createActivitySchedule(scope, values)
              : writer.createActivity(scope, values));
        } finally {
          listener.close();
        }
      }

      return FirebaseActivityCatalogRepository(
        scope,
        createInMirror: typed ? create : null,
        createScheduleInMirror: typed
            ? (values) => create(values, schedule: true)
            : null,
        editInMirror: typed && editTarget != null
            ? (id, values) {
                final target = editTarget!;
                final token = target.changeToken;
                if (id != target.activity.id || token == null) {
                  throw StateError('Activity changed; reopen the form');
                }
                return create({
                  ...values,
                  'edit': {
                    'id': id,
                    'mirrorId': target.mirrorId,
                    'changeToken': token,
                  },
                });
              }
            : null,
        scheduleEditor: typed && scheduleHistory != null
            ? () {
                final history = scheduleHistory!;
                final versions = {
                  if (scope.matches(history) && history.complete)
                    for (final row in history.ofKind('activitySchedules'))
                      row['id']: (row['mirrorId'], row['changeToken']),
                };
                return (id, values) async {
                  final version = versions['$id'];
                  if (version == null ||
                      version.$1 is! String ||
                      version.$2 is! String) {
                    throw StateError('Schedule changed; reopen the form');
                  }
                  final confirmed = await create({
                    ...values,
                    'edit': {
                      'id': id,
                      'mirrorId': version.$1,
                      'changeToken': version.$2,
                    },
                  }, schedule: true);
                  if (confirmed != id) {
                    throw StateError('Unexpected schedule confirmation ID');
                  }
                };
              }
            : null,
      );
    }, [scope, typed, editTarget, scheduleHistory]);
    return FamilyScopeGuard(
      scope: scope,
      compact: compact,
      child: ProviderScope(
        overrides: [
          activityCatalogRepositoryProvider.overrideWithValue(repository),
          activityCatalogMaximumDurationProvider.overrideWithValue(1440),
          formRouteGuardProvider.overrideWithValue(
            (nested) => FamilyActivityCatalogScope(
              scope: scope,
              editTarget: editTarget,
              scheduleHistory: scheduleHistory,
              child: nested,
            ),
          ),
        ],
        child: child,
      ),
    );
  }
}
