import 'dart:async';

import '../../../core/drift/database_impl.dart';
import '../../../features/family_chat/data/firestore_family_chat_reads.dart';
import '../../../features/family_request/data/family_decision_sdk_gateway.dart';
import '../../../features/family_request/domain/family_request.dart';
import '../notifications/pending_meal_decision_pushes.dart';
import 'meal_decision_edit_lock.dart';
import 'meal_decision_mirror_provider.dart';

/// Returns null when no eligible caregiver can receive the request.
Future<Map<String, dynamic>?> createSdkMealDecision({
  required DatabaseImpl db,
  required FamilyDecisionSdkGateway gateway,
  required String uid,
  required Map<String, Object?> values,
  Future<bool> Function()? allowRequest,
}) async {
  final mealId = int.parse('${values['mealId']}');
  final requestId = values['requestId'] as String;
  final sourceId = values['sourceId'] as String;
  final lock = MealDecisionEditLock(db);
  final lookup = await gateway.lookup(uid, requestId);
  if (!lookup.admitted) return null;
  final existing = lookup.request;
  if (existing != null) {
    final details = existing.details as MealDecisionRequestDetails;
    if (details.mealId != mealId || details.sourceId != sourceId) {
      throw const MealDecisionCreationRejected('Request ID already used');
    }
    if (details.mealChangeToken == null ||
        details.mirrorConsentRevision == null) {
      throw const MealDecisionCreationRejected(
        'The meal request uses an older mirror',
      );
    }
    return lock.create(
      mealId,
      requestId,
      () async => gateway.project(existing),
    );
  }
  final config = await FirestoreFamilyChatReads(
    gateway.firestore,
    gateway.currentUid,
  ).fetchConfiguration(uid);
  final eligible = await gateway.enabledCaregivers(
    (config['members'] as List).whereType<Map>().toList(),
  );
  if (eligible.isNotEmpty) {
    final recipient = eligible
        .where((member) => member['enabled'] == true)
        .firstOrNull;
    if (config['account']?['enabled'] == true &&
        config['policy']?['enabled'] == true &&
        recipient != null) {
      ({String mirrorId, String token, int consentRevision})? binding;
      final address = (
        familyId: config['familyId'] as String,
        requestId: requestId,
      );
      final result = await lock.create(
        mealId,
        requestId,
        () async {
          if (allowRequest != null && !await allowRequest()) {
            throw const MealDecisionCreationRejected(
              'Meal decision no longer requested',
            );
          }
          final meal = await db.mealDao.getMealById(mealId);
          if (meal == null) {
            throw const MealDecisionCreationRejected('Meal unavailable');
          }
          final confirmed = binding;
          if (confirmed == null) {
            throw const MealDecisionCreationRejected(
              'Meal is not synchronized',
            );
          }
          if (!await gateway.allowsDevice(uid)) {
            throw const MealDecisionCreationRejected(
              'Family phone is not active',
            );
          }
          await gateway.database.create(
            address: address,
            sender: (uid: uid, epoch: config['epoch'] as String),
            recipient: (
              uid: recipient['uid'] as String,
              epoch: recipient['epoch'] as String,
            ),
            expiresAt: DateTime.fromMillisecondsSinceEpoch(
              config['serverTime'] as int,
            ).add(const Duration(minutes: 5)),
            details: MealDecisionRequestDetails(
              mealMirrorId: confirmed.mirrorId,
              mealName: meal.name,
              mealId: mealId,
              sourceId: sourceId,
              mealChangeToken: confirmed.token,
              mirrorConsentRevision: confirmed.consentRevision,
              timeoutFallback: values['timeoutFallback'] as String,
              allowManualDecision:
                  values['allowManualDecision'] as bool? ?? true,
              advisorSuggestion: (values['advisorSuggestion'] as Map?)
                  ?.cast<String, Object?>(),
            ),
            eligibleCaregiverKeys: [
              for (final member in eligible)
                "${member['uid']}:${member['epoch']}",
            ],
            delivery: (
              accountOffGeneration: config['account']['offGeneration'] as int,
              familyOffGeneration: config['policy']['offGeneration'] as int,
            ),
          );
          final request = await gateway.database.read(address);
          if (request == null) {
            throw StateError('Meal decision write not visible');
          }
          final row = gateway.project(request);
          return row;
        },
        isMealConfirmed: () async {
          binding = await confirmedDecisionMealBinding(
            db,
            ownerUid: uid,
            sourceId: sourceId,
            mealId: mealId,
          );
          return binding != null;
        },
      );
      // Best effort metadata for notification recovery only; never change
      // request creation, acceptance, or its returned result.
      if (gateway.currentUid() == uid && result['requestId'] == requestId) {
        unawaited(
          PendingMealDecisionPushes()
              .recordOrigin(uid, requestId)
              .catchError((Object _) {}),
        );
      }
      return result;
    }
  }
  return null;
}
