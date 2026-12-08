import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../../../common/backend/authenticated_callable_transport.dart';
import '../../../family_request/domain/family_request.dart';
import '../../../family_request/domain/family_request_database.dart';
import '../../../low_treatment/data/repositories/family_treatment_journal.dart';
import '../../data/family_chat_database.dart';
import '../../domain/family_treatment_authorization.dart';
import '../../domain/family_treatment_carbs.dart';

typedef FamilyTreatmentResult = ({int? mealId, bool acknowledged});

class PatientTreatmentAuthorizationUnavailable extends StateError {
  PatientTreatmentAuthorizationUnavailable()
    : super('Patient authorization unavailable');
}

/// Replays only a previously persisted explicit consumption, never a new action.
Future<void> recoverFamilyTreatmentConsumptions({
  required ConfirmFamilyTreatment executor,
  required bool Function() admitted,
}) async {
  if (!admitted()) return;
  final guard = await executor.chatDb.activeChat();
  if (!admitted() ||
      guard['enabled'] != true ||
      guard['uid'] != executor.currentUid()) {
    return;
  }
  final scope = jsonDecode(guard['scope'] as String) as List;
  if (scope.length != 3 ||
      scope[0] != guard['uid'] ||
      scope[1] is! String ||
      scope[2] is! String) {
    return;
  }
  final installation = await executor.chatDb.fence.nextRegistration();
  if (!admitted() || !await executor._allowed(guard)) return;
  final pending = await executor.journal.pendingConsumptions(
    uid: scope[0] as String,
    familyId: scope[1] as String,
    epoch: scope[2] as String,
    installationId: installation['installationId'] as String,
  );
  for (final operation in pending) {
    if (!admitted() || !await executor._allowed(guard)) return;
    if (!operation.messageId.startsWith('request_')) {
      await executor.journal.cancelConsumption(operation);
      continue;
    }
    // Rotate before the remote request so a blocked item cannot starve later ones.
    await executor.journal.markConsumptionAttempt(operation);
    if (!admitted() || operation.authorization == null) continue;
    try {
      await executor.confirm(
        operation.messageId,
        recovery: true,
        actualQuantity: operation.actualQuantity,
        recoveryOperation: operation,
        recoveryGuard: guard,
        recoveryAdmitted: admitted,
      );
    } on TreatmentRequestClosed {
      await executor.journal.cancelConsumption(operation);
    } on CallableFailure catch (failure) {
      if (failure.rejectionCode == 'consumption-consent-revoked' ||
          failure.rejectionCode == 'consumption-unversioned-intent') {
        await executor.journal.cancelConsumption(operation);
      }
    } catch (_) {
      // Network, lease and patient initialization failures retain the intent.
    }
  }
}

FamilyRequestAddress _requestAddress(FamilyTreatmentOperation operation) => (
  familyId: operation.familyId,
  requestId: operation.messageId.substring('request_'.length),
);

String _requestOperationId(FamilyTreatmentOperation operation) => sha256
    .convert(utf8.encode('${operation.installationId}:${operation.proof}'))
    .toString();

Future<void> _finishTreatment(
  FamilyTreatmentOperation operation,
  FamilyRequestDatabase? database,
) async {
  final quantity = operation.actualQuantity;
  if (database == null || quantity == null) {
    throw StateError('Treatment request confirmation is unavailable');
  }
  await database.finishTreatment(
    _requestAddress(operation),
    operationId: _requestOperationId(operation),
    quantity: quantity,
  );
}

/// No chat admission is needed to acknowledge a clinical effect already saved.
Future<void> recoverFamilyTreatmentAcknowledgements({
  required FamilyTreatmentJournal journal,
  FamilyRequestDatabase? requestDatabase,
  required String? Function() currentUid,
}) async {
  final uid = currentUid();
  if (uid == null) return;
  for (final operation in await journal.pendingAcknowledgements(uid)) {
    if (currentUid() != uid) return;
    if (!operation.messageId.startsWith('request_')) continue;
    try {
      await journal.markAcknowledgementAttempt(operation);
      if (currentUid() != uid) return;
      await _finishTreatment(operation, requestDatabase);
      if (currentUid() != uid) return;
      await journal.acknowledge(operation);
    } catch (_) {
      // A failed finalization keeps the committed clinical record untouched.
    }
  }
}

/// A deliberate consumption confirmation, never a receipt or a promise to eat.
class ConfirmFamilyTreatment {
  const ConfirmFamilyTreatment({
    required this.chatDb,
    required this.journal,
    required this.currentUid,
    required this.clinicalAuthorized,
    required this.save,
    this.onPrepared,
    this.onCommitted,
    this.observedAuthorization,
    this.requestDatabase,
  });
  final FamilyChatDatabase chatDb;
  final FamilyTreatmentJournal journal;
  final FamilyRequestDatabase? requestDatabase;
  final String? Function() currentUid;
  final Future<bool> Function(String uid) clinicalAuthorized;
  final Future<int> Function(Map<String, dynamic> snapshot, int? confirmedAt)
  save;
  final Future<void> Function(String id, Map<String, dynamic> guard)?
  onPrepared;
  final Future<void> Function(int? confirmedAt)? onCommitted;
  final FamilyTreatmentAuthorization? Function()? observedAuthorization;

  Future<bool> _allowed(
    Map<String, dynamic> guard, {
    bool Function()? admitted,
  }) async {
    final uid = guard['uid'] as String;
    bool matches(Map<String, dynamic> value) =>
        value['enabled'] == true &&
        ['uid', 'scope', 'stamp'].every((key) => value[key] == guard[key]);
    if (admitted?.call() == false ||
        currentUid() != uid ||
        !matches(await chatDb.activeChat())) {
      return false;
    }
    if (!await clinicalAuthorized(uid)) return false;
    final latest = await chatDb.activeChat();
    return admitted?.call() != false && currentUid() == uid && matches(latest);
  }

  Future<FamilyTreatmentResult> confirm(
    String messageId, {
    double? actualQuantity,
    bool recovery = false,
    FamilyTreatmentOperation? recoveryOperation,
    Map<String, dynamic>? recoveryGuard,
    bool Function()? recoveryAdmitted,
    FamilyTreatmentAuthorization? acceptedAuthorization,
    Future<void> Function(int mealId)? onSaved,
  }) async {
    // Capture the version attached to the explicit action before any await.
    final observed = acceptedAuthorization ?? observedAuthorization?.call();
    if (!RegExp(r'^request_[A-Za-z0-9_-]{16,120}$').hasMatch(messageId)) {
      throw ArgumentError('Invalid request');
    }
    final guard = await chatDb.activeChat();
    if (recoveryGuard != null &&
        [
          'enabled',
          'uid',
          'scope',
          'stamp',
        ].any((key) => guard[key] != recoveryGuard[key])) {
      throw StateError('Recovery admission changed');
    }
    if (guard['uid'] is! String ||
        !await _allowed(guard, admitted: recoveryAdmitted)) {
      throw PatientTreatmentAuthorizationUnavailable();
    }
    final uid = guard['uid'] as String;
    final scope = jsonDecode(guard['scope'] as String) as List;
    if (scope.length != 3 ||
        scope[0] != uid ||
        scope[1] is! String ||
        scope[2] is! String) {
      throw StateError('Family scope unavailable');
    }
    final installation = await chatDb.fence.nextRegistration();
    final proof = base64Url
        .encode(List<int>.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    final existing = await journal.find(uid, scope[1] as String, messageId);
    if (recoveryOperation != null &&
        (existing == null ||
            existing.claimId != recoveryOperation.claimId ||
            existing.uid != recoveryOperation.uid ||
            existing.familyId != recoveryOperation.familyId ||
            existing.installationId != recoveryOperation.installationId ||
            existing.proof != recoveryOperation.proof)) {
      throw StateError('Recovery intention changed');
    }
    if (existing != null &&
        (existing.installationId != installation['installationId'] ||
            actualQuantity != null &&
                existing.actualQuantity != actualQuantity)) {
      throw StateError('Consumption intent is already fixed');
    }
    if (recovery &&
        (existing == null ||
            existing.installationId != installation['installationId'] ||
            actualQuantity != null &&
                existing.actualQuantity != actualQuantity)) {
      throw const CallableFailure(
        'failed-precondition',
        rejectionCode: 'consumption-intent-unavailable',
      );
    }
    if (existing?.mealId == null &&
        existing?.acknowledged != true &&
        !recovery &&
        observed == null) {
      throw const CallableFailure(
        'failed-precondition',
        rejectionCode: 'consumption-authorization-unavailable',
      );
    }
    final operation =
        existing ??
        await journal.prepare(
          uid: uid,
          familyId: scope[1] as String,
          messageId: messageId,
          installationId: installation['installationId'] as String,
          proof: proof,
          actualQuantity: actualQuantity,
          authorization: observed,
          authorized: () => _allowed(guard, admitted: recoveryAdmitted),
        );
    if (operation.mealId != null || operation.acknowledged) {
      return (
        mealId: operation.mealId,
        acknowledged: operation.acknowledged || await finish(operation),
      );
    }
    if (operation.cancelled) {
      throw const CallableFailure(
        'failed-precondition',
        rejectionCode: 'consumption-consent-revoked',
      );
    }
    if (operation.actualQuantity != null) {
      await onPrepared?.call(messageId, guard);
      if (actualQuantity == null) {
        throw const CallableFailure(
          'failed-precondition',
          rejectionCode: 'consumption-quantity-fixed',
        );
      }
    }
    if (operation.authorization == null) {
      throw const CallableFailure(
        'failed-precondition',
        rejectionCode: 'consumption-unversioned-intent',
      );
    }
    if (!recovery && operation.authorization != observed) {
      throw const CallableFailure(
        'failed-precondition',
        rejectionCode: 'consumption-consent-revoked',
      );
    }
    return _confirmRequest(
      operation,
      guard: guard,
      admitted: recoveryAdmitted,
      recovery: recovery,
      onSaved: onSaved,
    );
  }

  Future<FamilyTreatmentResult?> lookup(String messageId) async {
    final guard = await chatDb.activeChat();
    if (guard['uid'] is! String || !await _allowed(guard)) return null;
    final scope = jsonDecode(guard['scope'] as String) as List;
    final operation = await journal.find(
      guard['uid'] as String,
      scope[1] as String,
      messageId,
    );
    return operation == null
        ? null
        : (mealId: operation.mealId, acknowledged: operation.acknowledged);
  }

  Future<double?> lookupQuantity(String messageId) async {
    final guard = await chatDb.activeChat();
    if (guard['uid'] is! String || !await _allowed(guard)) return null;
    final scope = jsonDecode(guard['scope'] as String) as List;
    return (await journal.find(
      guard['uid'] as String,
      scope[1] as String,
      messageId,
    ))?.actualQuantity;
  }

  Future<FamilyTreatmentResult> _confirmRequest(
    FamilyTreatmentOperation operation, {
    required Map<String, dynamic> guard,
    required bool Function()? admitted,
    required bool recovery,
    required Future<void> Function(int)? onSaved,
  }) async {
    final database = requestDatabase;
    final authorization = operation.authorization;
    final quantity = operation.actualQuantity;
    if (database == null || authorization == null || quantity == null) {
      throw StateError('Treatment request confirmation is unavailable');
    }
    Future<bool> allowed() => _allowed(guard, admitted: admitted);
    if (!await allowed()) throw StateError('Treatment authorization changed');
    final elapsed = Stopwatch()..start();
    final request = await database.reserveTreatment(
      _requestAddress(operation),
      operationId: _requestOperationId(operation),
      quantity: quantity,
      authorization: (
        accountOffGeneration: authorization.accountOffGeneration,
        familyOffGeneration: authorization.familyOffGeneration,
      ),
    );
    final details = request.details;
    final mass = details.gramsPerUnit;
    final carbsPerUnit =
        details.carbsPerUnit ?? details.carbohydrates / details.quantity;
    final nutrition = familyTreatmentNutritionCarbs(quantity * carbsPerUnit);
    final limit = min(
      60000,
      request.expiresAt.difference(request.startedAt).inMilliseconds,
    );
    final snapshot = <String, dynamic>{
      'foodName': details.foodName,
      'quantity': quantity,
      'unit': mass == null ? 'portion' : details.unit,
      'carbsPerUnit': carbsPerUnit,
      if (mass != null) 'carbsPer100g': carbsPerUnit * 100 / mass,
      if (mass != null) 'grams': quantity * mass,
      'carbs': nutrition,
      'deliveryCarbs': familyTreatmentRecordedCarbs(nutrition),
    };
    final startedAt = request.startedAt.millisecondsSinceEpoch;
    var savedHere = false;
    final mealId = await journal.apply(
      operation,
      authorized: allowed,
      save: () async {
        final id = await save(snapshot, operation.confirmedAt);
        savedHere = true;
        return id;
      },
      elapsedMilliseconds: () => elapsed.elapsedMilliseconds,
      deadlineMilliseconds: limit,
      appliedAt: startedAt,
    );
    if (savedHere && currentUid() == operation.uid) {
      await onCommitted?.call(operation.confirmedAt);
    }
    final acknowledged = await finish(operation);
    if (savedHere && !recovery && currentUid() == operation.uid) {
      await onSaved?.call(mealId);
    }
    return (mealId: mealId, acknowledged: acknowledged);
  }

  /// Only an existing clinical result can finalize after OFF/unlink/expiry.
  Future<bool> finish(FamilyTreatmentOperation operation) async {
    final current = await journal.get(operation.claimId, operation.uid);
    if (current == null ||
        current.mealId == null ||
        currentUid() != operation.uid) {
      return false;
    }
    if (current.acknowledged) return true;
    try {
      await _finishTreatment(current, requestDatabase);
      if (currentUid() != current.uid) return false;
      await journal.acknowledge(current);
      return true;
    } catch (_) {
      // The clinical result remains committed; retry only this minimal ACK.
      return false;
    }
  }
}
