import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/dashboard/data/providers/time_now_provider.dart';
import '../../../core/domain/model/upcoming_activity.dart';
import '../../app_mode/application_permissions.dart';
import '../../l10n/language.dart';
import '../../presentation/widgets/activity_upcoming_sessions_view.dart';
import '../../presentation/widgets/upcoming_activities_controller.dart';
import '../family_access_scope.dart';
import '../family_upcoming_activity_reader.dart';
import 'family_plan_status_card.dart';
import 'family_planned_activity_card.dart';
import 'family_scope_guard.dart';

bool isUpcomingFamilyActivityPlan(Map plan) => const {
  'planActivity',
  'moveActivity',
  'confirmActivity',
  'skipActivity',
}.contains(plan['type']);

/// Firebase projection binding only. No patient scheduler or local writes.
class FamilyUpcomingActivities extends ConsumerWidget {
  const FamilyUpcomingActivities({
    super.key,
    required this.scope,
    required this.edit,
  });
  final FamilyAccessScope scope;
  final FamilyStatusEditor edit;
  bool canRecordHistory(
    UpcomingActivitiesController controller,
    UpcomingActivity row,
  ) =>
      scope.isCurrent &&
      scope.family.usesTypedRecords &&
      scope.family.complete &&
      !scope.family.failed &&
      row.activityLogId == null &&
      !scope.family.locked('activityOccurrences', row.id) &&
      !scope.family.monitored('activityOccurrences', row.id) &&
      controller.canRecordHistory(row.status, row.startedAt);

  bool canPlan(UpcomingActivitiesController controller, [int? id]) {
    if (!controller.permissions.canManageActivityOccurrence ||
        !scope.isCurrent ||
        !scope.family.complete ||
        scope.family.failed) {
      return false;
    }
    if (id == null) return true;
    final row = scope.family.rows['activityOccurrences/$id'];
    final payload = row?['payload'] as Map?;
    return row?['deleted'] != true &&
        payload != null &&
        controller.canManage(
          payload['status'] as String,
          payload['started_at'] as int,
        ) &&
        !scope.family.locked('activityOccurrences', id);
  }

  void retry(
    UpcomingActivitiesController controller,
    Map<String, dynamic> expected, {
    int? occurrenceId,
  }) {
    if (!canPlan(controller, occurrenceId) || expected['id'] == null) return;
    final family = scope.family;
    final current = family.plans
        .where((p) => p['id'] == expected['id'])
        .firstOrNull;
    if (current == null ||
        current['status'] != 'rejected' ||
        current['type'] != expected['type'] ||
        current['targetId'] != expected['targetId']) {
      return;
    }
    if (occurrenceId != null &&
        familyPlanForRecord(
              family.plans,
              'activityOccurrences',
              occurrenceId,
            )?['id'] !=
            current['id']) {
      return;
    }
    if (occurrenceId == null &&
        !showFamilyPlanStatus(current, family.rows.values)) {
      return;
    }
    edit(
      current['type'] as String,
      targetId: current['targetId'] as int?,
      initial: Map<String, dynamic>.from(current['values'] as Map),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(timeNowProvider).asData?.value ?? clock.now();
    final permissions = ref.watch(permissionsProvider);
    final controller = UpcomingActivitiesController(permissions, now);
    bool stillCanPlan([int? id]) => canPlan(
      UpcomingActivitiesController(ref.read(permissionsProvider), clock.now()),
      id,
    );
    return FamilyScopeGuard(
      scope: scope,
      child: ListenableBuilder(
        listenable: scope.family,
        builder: (context, _) {
          final family = scope.family;
          final rows = controller.visible(
            readFamilyUpcomingActivities(family, now),
          );
          return ActivityUpcomingSessionsView(
            emptyLabel: context.lang.familyUpcomingEmpty,
            entries: [
              for (final row in rows)
                Builder(
                  builder: (context) {
                    final id = row.id;
                    final proposal = familyPlanForRecord(
                      family.plans,
                      'activityOccurrences',
                      id,
                    );
                    return FamilyPlannedActivityCard(
                      startedAt: row.startedAt,
                      status: row.status,
                      recurring: row.recurring,
                      durationMinutes: row.durationMinutes,
                      originalStartedAt: row.originalStartedAt,
                      name: row.name ?? context.lang.familyPlanActivity,
                      locked: family.locked('activityOccurrences', id),
                      monitoring: family.monitored('activityOccurrences', id),
                      requestStatusLabel: familyPlanRecordLabel(
                        context,
                        family.plans,
                        'activityOccurrences',
                        id,
                      ),
                      onRetry:
                          canPlan(controller, id) &&
                              proposal?['status'] == 'rejected'
                          ? () => retry(
                              UpcomingActivitiesController(
                                ref.read(permissionsProvider),
                                clock.now(),
                              ),
                              proposal!,
                              occurrenceId: id,
                            )
                          : null,
                      onConfirm: canPlan(controller, id)
                          ? () {
                              if (stillCanPlan(id)) {
                                edit('confirmActivity', targetId: id);
                              }
                            }
                          : null,
                      onHistory: canRecordHistory(controller, row)
                          ? () {
                              final current = readFamilyUpcomingActivities(
                                family,
                                clock.now(),
                              ).where((item) => item.id == id).firstOrNull;
                              if (current != null &&
                                  current.startedAt == row.startedAt &&
                                  canRecordHistory(
                                    UpcomingActivitiesController(
                                      ref.read(permissionsProvider),
                                      clock.now(),
                                    ),
                                    current,
                                  )) {
                                edit('recordActivityHistory', targetId: id);
                              }
                            }
                          : null,
                      onSkip: canPlan(controller, id)
                          ? () {
                              if (stillCanPlan(id)) {
                                edit('skipActivity', targetId: id);
                              }
                            }
                          : null,
                      onMove: canPlan(controller, id)
                          ? () {
                              if (stillCanPlan(id)) {
                                edit(
                                  'moveActivity',
                                  targetId: id,
                                  initial: {
                                    'startedAt':
                                        (family.rows['activityOccurrences/$id']!['payload']
                                            as Map)['started_at'],
                                  },
                                );
                              }
                            }
                          : null,
                    );
                  },
                ),
              for (final plan in family.plans.where(
                (p) =>
                    isUpcomingFamilyActivityPlan(p) &&
                    showFamilyPlanStatus(p, family.rows.values),
              ))
                FamilyPlanStatusCard(
                  plan: plan,
                  onRetry: canPlan(controller) && plan['status'] == 'rejected'
                      ? () => retry(
                          UpcomingActivitiesController(
                            ref.read(permissionsProvider),
                            clock.now(),
                          ),
                          plan,
                        )
                      : null,
                ),
            ],
          );
        },
      ),
    );
  }
}
