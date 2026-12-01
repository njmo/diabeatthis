import 'dart:convert';

import '../../core/domain/model/activity.dart';
import '../../core/drift/database_impl.dart' show ActivityScheduleData;
import '../../features/activity/data/drafts/activity_draft.dart';
import '../../features/activity/data/drafts/activity_schedule_draft.dart';
import '../../features/activity/data/mappers/activity_draft_mapper.dart';
import '../planning/activity_catalog_repository.dart';
import '../planning/activity_schedule_activation_repository.dart';
import '../planning/activity_schedule_edit_repository.dart';
import '../planning/activity_schedule_values.dart';
import '../planning/family_activity_reference.dart';
import 'family_access_scope.dart';
import 'family_plan_scope.dart';

/// Operations that target an existing recurring rule (`activitySchedules`).
const scheduleCommands = [
  'setActivityScheduleEnabled',
  'updateActivitySchedule',
];

/// One pending activation or edit serializes further changes to a rule.
bool activityScheduleCommandPending(Iterable<Map> plans, int scheduleId) =>
    plans.any(
      (p) =>
          p['status'] == 'pending' &&
          p['targetId'] == scheduleId &&
          scheduleCommands.contains(p['type']),
    );

class FirebaseActivityCatalogRepository
    implements
        ActivityCatalogRepository,
        ActivityScheduleActivationRepository,
        ActivityScheduleEditRepository {
  FirebaseActivityCatalogRepository(
    this.scope, {
    this.createInMirror,
    this.createScheduleInMirror,
    this.editInMirror,
    this.scheduleEditor,
  }) : snapshot =
           (jsonDecode(jsonEncode(scope.family.rows.values.toList())) as List)
               .map((r) => Map<String, dynamic>.from(r as Map))
               .toList();
  final List<Map<String, dynamic>> snapshot;
  final FamilyAccessScope scope;
  final Future<int> Function(Map<String, Object?>)? createInMirror;
  final Future<int> Function(Map<String, Object?>)? createScheduleInMirror;
  final Future<int> Function(int, Map<String, Object?>)? editInMirror;
  final Future<void> Function(int, Map<String, Object?>) Function()?
  scheduleEditor;

  /// Uses the snapshot taken when the editor opened, so a newer mirrored
  /// revision of the rule or its future sessions rejects instead of
  /// overwriting unseen child edits.
  @override
  Future<void> updateSchedule(
    ActivityScheduleData rule,
    ActivityScheduleDraft schedule,
    int? duration,
  ) {
    if (!activityScheduleIsValid(
      schedule,
      duration: duration,
      maximumDuration: 1440,
      cloud: true,
    )) {
      throw ArgumentError('Invalid activity schedule');
    }
    final values = <String, Object?>{
      'schedule': activityScheduleValues(schedule, duration),
      'effectiveFrom': DateTime.now()
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch,
    };
    final edit = scheduleEditor?.call();
    return edit == null
        ? submit('updateActivitySchedule', rule.id, values)
        : edit(rule.id, values);
  }

  @override
  Future<void> setScheduleEnabled(ActivityScheduleData rule, bool enabled) {
    final values = <String, Object?>{
      'enabled': enabled,
      'effectiveFrom': DateTime.now()
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch,
    };
    final edit = scheduleEditor?.call();
    return edit == null
        ? FirebaseActivityCatalogRepository(
            scope,
          ).submit('setActivityScheduleEnabled', rule.id, values)
        : edit(rule.id, values);
  }

  @override
  ActivityCatalogRepository beginEdit() {
    scope.requireCurrent(complete: createInMirror == null);
    final editSchedule = scheduleEditor?.call();
    return FirebaseActivityCatalogRepository(
      scope,
      createInMirror: createInMirror,
      createScheduleInMirror: createScheduleInMirror,
      editInMirror: editInMirror,
      scheduleEditor: editSchedule == null ? null : () => editSchedule,
    );
  }

  Future<void> submit(
    String type,
    int? target,
    Map<String, dynamic> values,
  ) async {
    scope.requireCurrent();
    final family = scope.family;
    final scheduleCommand = scheduleCommands.contains(type);
    if (scheduleCommand &&
        target != null &&
        (family.locked('activitySchedules', target) ||
            activityScheduleCommandPending(family.plans, target))) {
      throw StateError('Schedule has a pending change');
    }
    if (!scheduleCommand &&
        target != null &&
        (type == 'updateActivity'
            ? family.locked('activities', target)
            : family.plans.any(
                (p) =>
                    p['status'] == 'pending' &&
                    p['targetId'] == target &&
                    [
                      'updateActivity',
                      'createActivitySchedule',
                    ].contains(p['type']),
              ))) {
      throw StateError('Activity has a pending change');
    }
    final plan = {'type': type, 'targetId': target, 'values': values};
    final base = familyPlanScope(snapshot, plan);
    if (jsonEncode(familyPlanVersions(base)) !=
        jsonEncode(
          familyPlanVersions(
            familyPlanScope(family.rows.values.toList(), plan),
          ),
        )) {
      throw StateError('Activity changed; reopen the form');
    }
    await family.submit(
      type: type,
      targetId: target,
      values: values,
      baseRows: base,
      expectedSource: scope.source!,
      expectedUid: scope.uid!,
    );
  }

  @override
  Future<Activity?> saveDefinition(
    ActivityDraft draft, {
    ActivityScheduleDraft? schedule,
  }) async {
    validateFamilyActivityDefinition(draft);
    if (schedule != null &&
        !activityScheduleIsValid(
          schedule,
          duration: draft.durationMinutes,
          maximumDuration: 1440,
          cloud: true,
        )) {
      throw ArgumentError('Invalid activity schedule');
    }
    final values = {
      'activity': {
        'name': draft.name.trim(),
        'percentagePre': draft.percentagePre,
        'percentagePost': draft.percentagePost,
        'durationMinutes': draft.durationMinutes,
      },
      'schedule': schedule == null
          ? null
          : activityScheduleValues(schedule, draft.durationMinutes),
    };
    final create = createInMirror;
    if (create != null &&
        draft.map(draft: (_) => true, existing: (_) => false)) {
      final id = await create(values);
      scope.requireCurrent(complete: false);
      return Activity(
        id: id,
        name: draft.name.trim(),
        percentagePre: draft.percentagePre,
        percentagePost: draft.percentagePost,
        durationMinutes: draft.durationMinutes,
      );
    }
    final edit = editInMirror;
    final target = draft.mapOrNull(existing: (item) => item.id);
    if (edit != null && target != null) {
      if (await edit(target, values) != target) {
        throw StateError('Unexpected activity confirmation ID');
      }
      scope.requireCurrent(complete: false);
      return draft.toDomain();
    }
    await draft.map(
      draft: (_) => submit('createActivity', null, values),
      existing: (item) => submit('updateActivity', item.id, values),
    );
    return null;
  }

  @override
  Future<void> addSchedule(
    Activity activity,
    ActivityScheduleDraft schedule,
    int? duration,
  ) async {
    if (!activityScheduleIsValid(
      schedule,
      duration: duration,
      maximumDuration: 1440,
      cloud: true,
    )) {
      throw ArgumentError('Invalid activity schedule');
    }
    final values = {'schedule': activityScheduleValues(schedule, duration)};
    final create = createScheduleInMirror;
    if (create != null) {
      scope.requireCurrent(complete: false);
      await create({...values, 'activityId': activity.id});
      return;
    }
    await submit('createActivitySchedule', activity.id, values);
  }
}
