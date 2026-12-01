import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/model/activity.dart';
import '../../../core/drift/database_impl.dart' show ActivityScheduleData;
import '../../../features/activity/presentation/widgets/activity_schedule_sheet.dart';
import '../../../features/activity/presentation/widgets/activity_schedules_section.dart';
import '../../app_mode/application_permissions.dart';
import '../../planning/activity_schedule_activation_repository.dart';
import '../family_access_scope.dart';
import '../family_planning_controller.dart';
import '../firebase_activity_catalog_repository.dart'
    show activityScheduleCommandPending;
import 'family_activity_catalog_scope.dart';

class FamilyActivitySchedules extends StatelessWidget {
  const FamilyActivitySchedules({
    super.key,
    required this.scope,
    required this.activity,
    this.publishedHistory,
  });
  final FamilyAccessScope scope;
  final Activity activity;
  final FamilyPlanningController? publishedHistory;
  @override
  Widget build(BuildContext context) => FamilyActivityCatalogScope(
    scope: scope,
    scheduleHistory: publishedHistory,
    child: Consumer(
      builder: (context, ref, _) {
        final canEditSchedule = ref
            .watch(permissionsProvider)
            .canSubmitFamilyPlan('updateActivitySchedule');
        Widget schedules() {
          final history = publishedHistory;
          final matchesScope =
              history == null || scope.matches(history) && history.complete;
          final rules =
              (matchesScope
                      ? (history ?? scope.family).ofKind('activitySchedules')
                      : const <Map<String, dynamic>>[])
                  .map((r) => r['payload'] as Map)
                  .where((p) => p['activity_id'] == activity.id)
                  .map(
                    (p) => ActivityScheduleData(
                      id: p['id'] as int,
                      activityId: activity.id,
                      weekdays: p['weekdays'] as String,
                      startMinute: p['start_minute'] as int,
                      durationMinutes: p['duration_minutes'] as int?,
                      confirmationMode: p['confirmation_mode'] as String,
                      previousDayMinute: p['previous_day_minute'] as int,
                      validFrom: p['valid_from'] as int,
                      validUntil: p['valid_until'] as int?,
                      enabled: p['enabled'] == 1,
                    ),
                  )
                  .toList();
          bool canChange(ActivityScheduleData rule) =>
              scope.isCurrent &&
              (history == null ? scope.family.complete : matchesScope) &&
              !scope.family.locked('activitySchedules', rule.id) &&
              !activityScheduleCommandPending(scope.family.plans, rule.id);
          return ActivitySchedulesSection.controlled(
            activity: activity,
            rules: rules,
            canChangeEnabled: canChange,
            edit: !canEditSchedule
                ? null
                : (rule) {
                    if (canChange(rule)) {
                      showActivityScheduleSheet(context, activity, rule: rule);
                    }
                  },
            changeEnabled: (rule, enabled) => ref
                .read(activityScheduleActivationRepositoryProvider)
                .setScheduleEnabled(rule, enabled),
            onAdd: () {
              if (scope.isCurrent &&
                  (history == null ? scope.family.complete : matchesScope)) {
                showActivityScheduleSheet(context, activity);
              }
            },
          );
        }

        return publishedHistory == null
            ? schedules()
            : ListenableBuilder(
                listenable: publishedHistory!,
                builder: (_, _) => schedules(),
              );
      },
    ),
  );
}
