import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../core/drift/database_impl.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../activity/activity_occurrence_preparation.dart';
import '../ingredient_catalog/catalog_ingredient.dart';
import '../ingredient_catalog/ingredient_catalog_repository.dart';
import '../ingredient_catalog/ingredient_identity.dart';
import '../planning/activity_schedule_values.dart';
import '../planning/family_activity_reference.dart';
import '../planning/family_ingredient_draft_values.dart';
import '../planning/is_upcoming_activity_occurrence.dart';
import 'apply_family_plan_use_case.dart';
import 'typed_caregiver_ingredient_receiver.dart';

/// A caregiver request whose domain object still waits for the child's Drift
/// ID. The document ID is the operation ID and is stable across retries.
final class CaregiverDomainOperation {
  const CaregiverDomainOperation({
    required this.operationId,
    required this.authorUid,
    required this.consentRevision,
    required this.kind,
    required this.payload,
    this.id,
  });

  final String operationId;
  final String authorUid;
  final int consentRevision;
  final String kind;
  final Map<String, Object?> payload;
  final int? id;
}

/// Direct SDK access to caregiver operations in the child's current source.
/// This path does not use the legacy plan claim or acknowledgement callables.
abstract interface class CaregiverDomainOperationInbox {
  /// Server-confirmed operations without an assigned ID in [scope].
  Stream<CaregiverDomainOperation> pending(TypedFamilyMirrorScope scope);

  /// Rereads one operation from the server. Returns null when the server does
  /// not let the child read it (e.g. the author no longer manages the child),
  /// when it is already bound, or when the consent revision differs.
  Future<CaregiverDomainOperation?> authorize(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  );

  /// Writes the Drift ID into the same operation document.
  Future<void> bind(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
    int id,
  );

  Future<void> reject(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  );
}

/// Applies one operation with the child's normal Drift write and returns the
/// committed domain ID. Replays of the same operation return the same ID.
typedef CaregiverDomainOperationHandler =
    Future<int> Function(
      TypedFamilyMirrorScope scope,
      CaregiverDomainOperation operation,
    );

/// Receives caregiver operations on the child: authorizes each one with the
/// server, writes it through the normal local path, binds the Drift ID and
/// leaves publication of the new rows to the ordinary mirror.
final class TypedCaregiverOperationReceiver {
  TypedCaregiverOperationReceiver({
    required this.inbox,
    required this.db,
    Map<String, CaregiverDomainOperationHandler>? handlers,
    IngredientCatalogRepository? catalog,
  }) : handlers =
           handlers ??
           {
             'ingredient': ingredientHandler(db),
             'meals': mealHandler(db, catalog),
             'activities': activityHandler(db, 'createActivity'),
             'activitySchedules': activityHandler(db, 'createActivitySchedule'),
             'activityOccurrences': activityHandler(db, 'planActivity'),
             'activityLogs': activityHandler(db, 'logActivity'),
           };

  final CaregiverDomainOperationInbox inbox;
  final DatabaseImpl db;

  /// Kinds without a handler stay pending for a client that supports them.
  final Map<String, CaregiverDomainOperationHandler> handlers;

  /// Binds eligible operations independently and reports the first retryable
  /// failure after processing the rest of the batch.
  Future<int> receivePending(
    TypedFamilyMirrorScope scope, {
    required Future<bool> Function() permitted,
  }) async {
    if (!await permitted()) return 0;
    var bound = 0;
    (Object, StackTrace)? failure;
    await for (final listed in inbox.pending(scope)) {
      if (!await permitted()) break;
      try {
        if (!_eligible(scope, listed)) continue;
        final operation = await inbox.authorize(scope, listed);
        if (operation == null || !_eligible(scope, operation)) continue;
        if (!await permitted()) break;
        if (await _rejected(scope, operation)) {
          if (!await permitted()) break;
          await inbox.reject(scope, operation);
          continue;
        }
        final int id;
        try {
          id = await handlers[operation.kind]!(scope, operation);
        } on Object catch (error) {
          if (!_isInvalidRequest(error)) rethrow;
          await _reject(scope, operation, error);
          if (!await permitted()) break;
          await inbox.reject(scope, operation);
          continue;
        }
        if (!await permitted()) break;
        await inbox.bind(scope, operation, id);
        bound++;
      } on Object catch (error, stack) {
        failure ??= (error, stack);
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    return bound;
  }

  bool _eligible(TypedFamilyMirrorScope scope, CaregiverDomainOperation op) =>
      op.id == null &&
      op.consentRevision == scope.consentRevision &&
      op.authorUid.isNotEmpty &&
      op.authorUid != scope.ownerUid &&
      handlers.containsKey(op.kind);

  // Operation IDs are unique within a Firestore collection. The original
  // ingredient key stays readable for installations with existing receipts.
  String _rejectionKey(CaregiverDomainOperation operation) =>
      operation.kind == 'ingredient'
      ? operation.operationId
      : '${operation.kind}/${operation.operationId}';

  Future<bool> _rejected(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) async {
    final row = await db
        .customSelect(
          'SELECT 1 FROM typed_caregiver_operation_rejection '
          'WHERE owner_uid=? AND source_id=? AND consent_revision=? '
          'AND kind=? AND operation_id IN (?, ?) LIMIT 1',
          variables: [
            Variable(scope.ownerUid),
            Variable(scope.sourceId),
            Variable(scope.consentRevision),
            Variable(operation.kind),
            Variable(operation.operationId),
            Variable(_rejectionKey(operation)),
          ],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// Save the decision before acknowledging it remotely so a retry cannot
  /// apply a locally rejected operation.
  Future<void> _reject(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
    Object error,
  ) async {
    await db.customStatement(
      'INSERT OR IGNORE INTO typed_caregiver_operation_rejection '
      '(owner_uid, source_id, consent_revision, operation_id, kind, reason) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        scope.ownerUid,
        scope.sourceId,
        scope.consentRevision,
        _rejectionKey(operation),
        operation.kind,
        error.runtimeType.toString(),
      ],
    );
  }
}

/// Payload shape or validation failures. Scope and storage failures are
/// retried on the next run instead.
bool _isInvalidRequest(Object error) =>
    error is ArgumentError || error is FormatException;

T _decodePayload<T>(T Function() decode) {
  try {
    return decode();
  } on TypeError {
    throw const FormatException('Invalid caregiver payload shape');
  }
}

CaregiverDomainOperationHandler activityHandler(DatabaseImpl db, String type) {
  final receiver = TypedCaregiverIngredientReceiver(db);
  return (scope, operation) {
    final values = Map<String, dynamic>.from(operation.payload);
    if (type == 'planActivity' && values.containsKey('edit')) {
      final action = values['action'];
      if (action is! String ||
          !const {
            'confirmActivity',
            'skipActivity',
            'moveActivity',
            'recordActivityHistory',
          }.contains(action) ||
          (action == 'moveActivity' && values['startedAt'] is! int)) {
        throw const FormatException('Invalid activity occurrence edit');
      }
      return _editPublishedRecord(
        db,
        receiver,
        scope,
        operation,
        values,
        action,
      );
    }
    final draft = _decodePayload(() => familyInlineActivity(values));
    final id = values['activityId'];
    final scheduleEdit =
        type == 'createActivitySchedule' && values.containsKey('edit');
    if (!scheduleEdit &&
        draft == null &&
        (type == 'createActivity' || id is! int || id < 1)) {
      throw ArgumentError('Invalid activity definition');
    }
    final startedAt = values['startedAt'];
    if ((type == 'planActivity' || type == 'logActivity') &&
        (startedAt is! int || startedAt <= 0)) {
      throw ArgumentError('Invalid activity start time');
    }
    if (type == 'planActivity') {
      final duration = values['durationMinutes'];
      if (duration is! int || duration < 1 || duration > 1440) {
        throw ArgumentError('Invalid activity duration');
      }
    }
    if (type == 'logActivity') {
      final start = DateTime.fromMillisecondsSinceEpoch(startedAt as int);
      final endedAt = values['endedAt'];
      if (endedAt is! int) throw ArgumentError('Invalid activity end time');
      final end = DateTime.fromMillisecondsSinceEpoch(endedAt);
      if (!end.isAfter(start) ||
          end.isAfter(DateTime.now()) ||
          end.difference(start).inMinutes > 1440) {
        throw ArgumentError('Invalid historical activity interval');
      }
    }
    final schedule = _decodePayload(() => values['schedule'] as Map?);
    if (type == 'createActivitySchedule' &&
        !scheduleEdit &&
        (schedule == null || draft != null)) {
      throw ArgumentError('A schedule requires an existing activity');
    }
    if (schedule != null &&
        !_decodePayload(
          () => activityScheduleIsValid(
            activityScheduleFromValues(schedule),
            duration: schedule['durationMinutes'] as int?,
            maximumDuration: 1440,
            cloud: true,
          ),
        )) {
      throw ArgumentError('Invalid activity schedule');
    }
    if (scheduleEdit) {
      if (values['effectiveFrom'] is! int ||
          (schedule == null
              ? values['enabled'] is! bool
              : values.containsKey('enabled'))) {
        throw const FormatException('Invalid activity schedule edit');
      }
      return _editPublishedRecord(
        db,
        receiver,
        scope,
        operation,
        values,
        schedule == null
            ? 'setActivityScheduleEnabled'
            : 'updateActivitySchedule',
      );
    }
    if (type == 'createActivity' && values.containsKey('edit')) {
      return _editPublishedRecord(
        db,
        receiver,
        scope,
        operation,
        values,
        'updateActivity',
      );
    }
    return receiver.receiveRecord(
      scope,
      operationId: operation.operationId,
      payload: values,
      kind: operation.kind,
      save: () async =>
          await ApplyFamilyPlanUseCase(db).applyDomainPlan({
            'type': type,
            'targetId': type == 'createActivitySchedule' ? id : null,
            'values': values,
          }, const {}) ??
          (throw StateError('Activity write returned no ID')),
    );
  };
}

Future<int> _editPublishedRecord(
  DatabaseImpl db,
  TypedCaregiverIngredientReceiver receiver,
  TypedFamilyMirrorScope scope,
  CaregiverDomainOperation operation,
  Map<String, dynamic> values,
  String type, {
  Map<String, CatalogIngredient> catalogIngredients = const {},
}) async {
  final edit = values['edit'];
  if (edit is! Map ||
      edit['id'] is! int ||
      edit['mirrorId'] is! String ||
      edit['changeToken'] is! String) {
    throw const FormatException('Invalid published record edit');
  }
  final id = edit['id'] as int;
  if (id < 1) {
    throw const FormatException('Invalid published record edit');
  }
  return receiver.receiveRecord(
    scope,
    operationId: operation.operationId,
    payload: values,
    kind: operation.kind,
    bindDocumentKey: false,
    save: () async {
      final confirmed = await TypedFamilyMirrorStore(
        db,
      ).confirmedRecordVersion(scope, kind: operation.kind, id: '$id');
      if (confirmed == null ||
          confirmed.mirrorId != edit['mirrorId'] ||
          confirmed.token != edit['changeToken']) {
        throw const FormatException('Record changed before caregiver edit');
      }
      if (type == 'updateMeal') {
        final meal = await db.mealDao.getMealById(id);
        if (meal == null ||
            meal.status != 'planned' ||
            meal.purpose != 'meal') {
          throw const FormatException('Meal is no longer editable');
        }
      }
      if (operation.kind == 'activityOccurrences') {
        final now = clock.now();
        final row = await (db.select(
          db.activityOccurrence,
        )..where((row) => row.id.equals(id))).getSingleOrNull();
        final eligible =
            row != null &&
            (type == 'recordActivityHistory'
                ? row.activityLogId == null &&
                      canRecordMissedActivityOccurrence(
                        status: row.status,
                        startedAt: row.startedAt,
                        now: now,
                      )
                : row.startedAt > now.millisecondsSinceEpoch &&
                      (type == 'confirmActivity'
                          ? row.status == 'pending'
                          : const {
                              'pending',
                              'planned',
                            }.contains(row.status)) &&
                      !activityOccurrencePreparationStarted(
                        startedAt: row.startedAt,
                        targetRequestedAt: row.targetRequestedAt,
                        now: now.millisecondsSinceEpoch,
                      ));
        if (!eligible) {
          throw const FormatException(
            'Activity occurrence is no longer eligible',
          );
        }
      }
      final plan = <String, dynamic>{
        'type': type,
        'targetId': id,
        'values': values,
      };
      final writer = ApplyFamilyPlanUseCase(db);
      if (await writer.monitored(plan)) {
        throw const FormatException('Record is already monitored');
      }
      final cancelledOccurrences = <int>[
        if (operation.kind == 'activityOccurrences') id,
        if (operation.kind == 'activitySchedules' && values['enabled'] != true)
          for (final row
              in await (db.select(db.activityOccurrence)..where(
                    (row) =>
                        row.scheduleId.equals(id) &
                        row.startedAt.isBiggerThanValue(
                          clock.now().millisecondsSinceEpoch,
                        ),
                  ))
                  .get())
            row.id,
      ];
      await writer.applyDomainPlan(plan, catalogIngredients);
      if (await writer.monitored(plan)) {
        throw const FormatException('Record became monitored during the edit');
      }
      for (final occurrenceId in cancelledOccurrences) {
        await db.customStatement(
          'INSERT OR IGNORE INTO family_plan_notification_cancellations(operation_id,occurrence_id) VALUES(?,?)',
          ['typed/${operation.kind}/${operation.operationId}', occurrenceId],
        );
      }
      return id;
    },
  );
}

/// Revalidates with the caregiver creator's own rules before the local insert.
CaregiverDomainOperationHandler ingredientHandler(DatabaseImpl db) {
  final receiver = TypedCaregiverIngredientReceiver(db);
  return (scope, operation) {
    final payload = operation.payload;
    if (!payload.keys.every(familyIngredientDraftKeys.contains)) {
      throw ArgumentError('Unexpected caregiver ingredient fields');
    }
    final normalized = _decodePayload(
      () =>
          familyIngredientDraftValues(familyIngredientDraftFromValues(payload)),
    );
    return receiver.receive(
      scope,
      operationId: operation.operationId,
      payload: normalized,
    );
  };
}

CaregiverDomainOperationHandler mealHandler(
  DatabaseImpl db,
  IngredientCatalogRepository? catalog,
) {
  final receiver = TypedCaregiverIngredientReceiver(db);
  return (scope, operation) async {
    final payload = operation.payload;
    final name = payload['name'];
    final ingredients = payload['ingredients'];
    final notes = payload['notes'];
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 120 ||
        notes is! String ||
        notes.length > 2000 ||
        payload['category'] is! String ||
        (payload['plannedAt'] != null && payload['plannedAt'] is! int) ||
        (payload['plannedDay'] != null && payload['plannedDay'] is! String) ||
        ingredients is! List ||
        ingredients.isEmpty ||
        ingredients.length > 30) {
      throw ArgumentError('Invalid planned meal');
    }
    final resolved = <String, CatalogIngredient>{};
    for (final item in ingredients) {
      if (item is! Map ||
          item['grams'] is! num ||
          (item['ingredientId'] != null && item['ingredientId'] is! int)) {
        throw ArgumentError('Invalid meal ingredient');
      }
      final inline = item['ingredient'];
      if (inline is Map &&
          inline.keys.every(familyIngredientDraftKeys.contains)) {
        _decodePayload(() => familyIngredientDraftFromValues(inline));
      }
      final catalogId = item['catalogId'];
      if (catalogId == null) continue;
      if (catalogId is! String) throw ArgumentError('Invalid catalog ID');
      if (catalog == null) throw StateError('Catalog unavailable');
      final value = await catalog.get(
        IngredientIdentity(
          source: IngredientSource.firebase,
          sourceId: catalogId,
        ),
      );
      if (value.revision != item['catalogRevision']) {
        throw ArgumentError('Catalog revision changed');
      }
      resolved[catalogId] = value;
    }
    if (payload.containsKey('edit')) {
      return _editPublishedRecord(
        db,
        receiver,
        scope,
        operation,
        Map<String, dynamic>.from(payload),
        'updateMeal',
        catalogIngredients: resolved,
      );
    }
    return receiver.receiveRecord(
      scope,
      operationId: operation.operationId,
      payload: payload,
      kind: 'meals',
      save: () async =>
          await ApplyFamilyPlanUseCase(db).applyDomainPlan({
            'type': 'createMeal',
            'values': payload,
          }, resolved) ??
          (throw StateError('Meal write returned no ID')),
    );
  };
}
