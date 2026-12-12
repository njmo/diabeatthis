import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:collection/collection.dart';

import '../../../core/data_sources/firestore/family_membership_path.dart';
import '../../../common/meal_advisor/meal_decision_answer.dart';
import '../../family_chat/data/firestore_family_chat_reads.dart';
import '../domain/family_request.dart';
import 'firestore_family_request_database.dart';

class FamilyDecisionSdkGateway {
  const FamilyDecisionSdkGateway(
    this.firestore,
    this.currentUid, {
    this.deviceAdmission,
  });

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  final Future<bool> Function(String uid)? deviceAdmission;

  Future<bool> allowsDevice(String uid) async =>
      currentUid() == uid &&
      (deviceAdmission == null || await deviceAdmission!(uid)) &&
      currentUid() == uid;

  FirestoreFamilyRequestDatabase get database =>
      FirestoreFamilyRequestDatabase(firestore);

  Future<({String familyId, FamilyRequestParticipant member})?> scope(
    String uid,
  ) async {
    if (!await allowsDevice(uid)) return null;
    // fetchSettings already resolves and verifies membership transactionally.
    final settings = await FirestoreFamilyChatReads(
      firestore,
      currentUid,
    ).fetchSettings(uid);
    if (currentUid() != uid || settings['familyId'] is! String) return null;
    return (
      familyId: settings['familyId'] as String,
      member: (uid: uid, epoch: settings['epoch'] as String),
    );
  }

  Future<void> configure(String uid, bool enabled) async {
    if (currentUid() != uid) throw StateError('Family account changed');
    await firestore.doc('familyMealDecisionPreferences/$uid').set({
      'enabled': enabled,
    });
  }

  Future<List<Map>> enabledCaregivers(List<Map> members) async {
    final managers = members.where(
      (member) => member['role'] == 'managingCaregiver',
    );
    final enabled = await Future.wait(
      managers.map((member) async {
        final row = await firestore
            .doc('familyMealDecisionPreferences/${member['uid']}')
            .get(const GetOptions(source: Source.server));
        return row.data()?['enabled'] == true ? member : null;
      }),
    );
    return enabled.whereType<Map>().toList();
  }

  Future<List<Map>?> caregivers(String uid) async {
    const server = GetOptions(source: Source.server);
    final binding = (await firestore.doc(familyMembershipPath(uid)).get(server))
        .data();
    final familyId = binding?['familyId'];
    if (familyId is! String) return null;
    final family = firestore.doc('families/$familyId');
    final roster = (await family.get(server)).data();
    final ids =
        (roster?['managerUids'] as List?)?.whereType<String>() ??
        const <String>[];
    final profiles = await Future.wait(
      ids.map((id) async {
        final profile =
            (await family.collection('chatProfiles').doc(id).get(server))
                .data();
        return <String, dynamic>{
          ...?profile,
          'uid': id,
          'role': 'managingCaregiver',
        };
      }),
    );
    final enabled = await enabledCaregivers(profiles);
    if (currentUid() != uid) throw StateError('Family account changed');
    return [
      for (final profile in profiles)
        {
          ...profile,
          'enabled': enabled.any((row) => row['uid'] == profile['uid']),
        },
    ];
  }

  Stream<List<FamilyRequest>> watch(
    String familyId,
    FamilyRequestParticipant member, {
    required bool child,
  }) => database
      .decisionInbox(familyId, member: member, child: child)
      .snapshots(includeMetadataChanges: true)
      .where(
        (event) =>
            !event.metadata.isFromCache &&
            !event.metadata.hasPendingWrites &&
            currentUid() == member.uid,
      )
      .distinct(
        (previous, next) => const DeepCollectionEquality().equals(
          [
            for (final doc in previous.docs) [doc.id, doc.data()],
          ],
          [
            for (final doc in next.docs) [doc.id, doc.data()],
          ],
        ),
      )
      .asyncMap(
        (event) async => await allowsDevice(member.uid)
            ? database.decodeDecisionInbox(familyId, event)
            : <FamilyRequest>[],
      );

  Future<FamilyRequest?> find(String uid, String requestId) async =>
      (await lookup(uid, requestId)).request;

  /// Separate a confirmed missing request from denied admission, so callers
  /// need not repeat the same admission check before looking up a request.
  Future<({bool admitted, FamilyRequest? request})> lookup(
    String uid,
    String requestId,
  ) async {
    if (!await allowsDevice(uid)) return (admitted: false, request: null);
    final binding =
        (await firestore
                .doc(familyMembershipPath(uid))
                .get(const GetOptions(source: Source.server)))
            .data();
    final familyId = binding?['familyId'];
    if (currentUid() != uid || familyId is! String)
      return (admitted: false, request: null);
    final request = await database.read((
      familyId: familyId,
      requestId: requestId,
    ));
    if (currentUid() != uid) return (admitted: false, request: null);
    return (
      admitted: true,
      request: request?.details is MealDecisionRequestDetails ? request : null,
    );
  }

  Map<String, dynamic> project(FamilyRequest request) {
    final details = request.details as MealDecisionRequestDetails;
    final result = request.result as MealDecisionRequestResult?;
    final status = switch (request.statusAt(DateTime.now())) {
      FamilyRequestStatus.pending => 'waiting',
      FamilyRequestStatus.answered => 'answered',
      FamilyRequestStatus.processing => 'accepting',
      FamilyRequestStatus.accepted => 'accepted',
      _ => 'expired',
    };
    final shared = request.eligibleCaregiverKeys.isNotEmpty;
    final claimant = shared ? request.claimedByUid : request.recipient.uid;
    final presence = request.decisionPresence;
    return {
      'id': request.address.requestId,
      'requestId': request.address.requestId,
      'familyId': request.address.familyId,
      'requestStorage': 'sdk',
      'ownerUid': request.sender.uid,
      'sourceId': details.sourceId,
      'mealId': details.mealId.toString(),
      'mealMirrorId': details.mealMirrorId,
      if (details.mealChangeToken != null)
        'mealChangeToken': details.mealChangeToken,
      if (details.mirrorConsentRevision != null)
        'mirrorConsentRevision': details.mirrorConsentRevision,
      'mealName': details.mealName,
      'timeoutFallback': details.timeoutFallback,
      'allowManualDecision': details.allowManualDecision,
      if (details.advisorSuggestion != null)
        'advisorSuggestion': details.advisorSuggestion,
      'createdAt': request.createdAt.millisecondsSinceEpoch,
      'deadline': request.expiresAt.millisecondsSinceEpoch,
      'status': status,
      'claimAvailable': status == 'waiting' && claimant == null,
      'claimedByUid': claimant,
      'handoverFromUid': request.handoverFromUid,
      if (presence != null && presence.uid == claimant) ...{
        'stage': presence.stage,
        'presentUntil': presence.present
            ? presence.updatedAt
                  .add(const Duration(seconds: 45))
                  .millisecondsSinceEpoch
            : 0,
      },
      'members': [
        for (final uid
            in shared
                ? request.eligibleCaregiverKeys.map(
                    (key) => key.split(':').first,
                  )
                : [request.recipient.uid])
          {
            'uid': uid,
            'enabled': true,
            'status': uid == claimant ? 'claimed' : 'available',
          },
      ],
      if (request.status == FamilyRequestStatus.rejected)
        'terminalReason': 'allCaregiversDeclined',
      if (result != null)
        'response': {
          'type': result.answer.name,
          'message': result.message,
          'minutes': result.minutes,
          'caregiverUid': claimant,
          'respondedAt': request.resolvedAt?.millisecondsSinceEpoch,
        },
    };
  }

  Future<Map<String, dynamic>> execute(
    FamilyRequestAddress address,
    String action,
    Map<String, Object?> values,
    String uid,
  ) async {
    if (!await allowsDevice(uid))
      throw StateError('Family phone is not active');
    switch (action) {
      case 'claim':
        await database.assignDecision(address, uid: uid);
      case 'delegate':
        await database.assignDecision(
          address,
          uid: uid,
          delegateTo: values['caregiverUid'] as String,
        );
      case 'heartbeat':
        await database.updateDecisionPresence(
          address,
          uid: uid,
          stage: values['stage'] as String,
          present: values['present'] as bool,
        );
      case 'decline':
        await database.rejectDecision(address);
      case 'respond':
        final answer = values['decision'] as Map;
        await database.answerDecision(
          address,
          MealDecisionRequestResult(
            answer: MealDecisionAnswer.values.byName(answer['type'] as String),
            message: answer['message'] as String? ?? '',
            minutes: answer['minutes'] as int?,
          ),
        );
      case 'prepareAcceptance':
        final token = database.decisionAcceptanceToken(address, uid);
        final at = await database.reserveDecisionAcceptance(
          address,
          operationId: token,
        );
        return {
          'requestId': address.requestId,
          'acceptanceToken': token,
          'acceptanceUntil': at
              .add(const Duration(seconds: 60))
              .millisecondsSinceEpoch,
        };
      case 'acknowledge':
        await database.finishDecisionAcceptance(
          address,
          operationId: values['acceptanceToken'] as String,
        );
      case 'abortAcceptance':
        await database.endDecision(
          address,
          operationId: values['acceptanceToken'] as String,
        );
      case 'expire':
        await database.endDecision(address);
      default:
        throw StateError('Action unavailable for this meal decision');
    }
    final request = await database.read(address);
    return request == null ? {} : project(request);
  }
}
