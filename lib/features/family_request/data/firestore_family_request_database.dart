import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../common/meal_advisor/meal_decision_answer.dart';
import '../../../common/privacy/data_consent.dart';
import '../../family_chat/data/firestore_family_chat_writer.dart';
import '../domain/family_request.dart';
import '../domain/family_request_database.dart';

final class FirestoreFamilyRequestDatabase implements FamilyRequestDatabase {
  const FirestoreFamilyRequestDatabase(
    this.firestore, {
    this.currentUid,
    this.hasFamilyConsent,
  });

  final FirebaseFirestore firestore;
  final String? Function()? currentUid;
  final Future<bool> Function(String uid)? hasFamilyConsent;

  String? _signedInUid() {
    final resolveUid = currentUid;
    return resolveUid != null
        ? resolveUid()
        : FirebaseAuth.instanceFor(app: firestore.app).currentUser?.uid;
  }

  Future<bool> _allowsDecisionResponse(String uid) async {
    if (_signedInUid() != uid) return false;
    final allowed =
        await (hasFamilyConsent?.call(uid) ??
            DataConsentStore.instance.has(
              DataConsentScope.family,
              subject: uid,
              fresh: true,
            ));
    return allowed && _signedInUid() == uid;
  }

  DocumentReference<Map<String, dynamic>> _document(
    FamilyRequestAddress address,
  ) => firestore
      .collection('families')
      .doc(address.familyId)
      .collection('requests')
      .doc(address.requestId);

  @override
  Stream<FamilyRequest?> watch(FamilyRequestAddress address) =>
      _document(address)
          .snapshots(includeMetadataChanges: true)
          .where(
            (snapshot) =>
                !snapshot.metadata.isFromCache &&
                !snapshot.metadata.hasPendingWrites,
          )
          .map((snapshot) {
            final data = snapshot.data();
            return data == null ? null : _decode(address, data);
          });

  @override
  Future<FamilyRequest?> read(FamilyRequestAddress address) async {
    final snapshot = await _document(
      address,
    ).get(const GetOptions(source: Source.server));
    final data = snapshot.data();
    return data == null ? null : _decode(address, data);
  }

  @override
  Future<
    ({TreatmentRequestDetails details, DateTime startedAt, DateTime expiresAt})
  >
  reserveTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
    required FamilyRequestChatDelivery authorization,
  }) async {
    final document = _document(address);
    final FamilyRequest next;
    try {
      next = await firestore.runTransaction((tx) async {
        final previous = (await tx.get(document)).data();
        if (previous?['type'] == 'treatment' &&
            const {
              'confirmed',
              'rejected',
              'expired',
            }.contains(previous?['status'])) {
          throw const TreatmentRequestClosed();
        }
        if (previous == null ||
            previous['type'] != 'treatment' ||
            (previous['status'] != 'pending' &&
                !(previous['status'] == 'processing' &&
                    previous['processingId'] == operationId &&
                    previous['processingQuantity'] == quantity))) {
          throw StateError('Treatment request cannot be reserved');
        }
        tx.update(document, {
          'status': 'processing',
          'processingId': operationId,
          'processingQuantity': quantity,
          'processingAt': FieldValue.serverTimestamp(),
          'accountOffGeneration': authorization.accountOffGeneration,
          'familyOffGeneration': authorization.familyOffGeneration,
        });
        return _decode(address, previous);
      });
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      try {
        await firestore.runTransaction((tx) async {
          tx.update(document, {
            'status': 'expired',
            'resolvedAt': FieldValue.serverTimestamp(),
          });
        });
      } on FirebaseException {
        throw error;
      }
      throw const TreatmentRequestClosed();
    }
    final committed = (await document.get(
      const GetOptions(source: Source.server),
    )).data();
    if (committed?['processingId'] != operationId ||
        committed?['processingAt'] is! Timestamp ||
        committed?['status'] != 'processing') {
      throw StateError('Treatment reservation changed');
    }
    return (
      details: next.details as TreatmentRequestDetails,
      startedAt: (committed!['processingAt'] as Timestamp).toDate(),
      expiresAt: next.expiresAt,
    );
  }

  @override
  Future<void> finishTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
  }) => firestore.runTransaction((tx) async {
    final document = _document(address);
    final current = (await tx.get(document)).data();
    if (current == null ||
        current['type'] != 'treatment' ||
        current['processingId'] != operationId ||
        current['processingQuantity'] != quantity) {
      throw StateError('Treatment reservation changed');
    }
    if (current['status'] == 'confirmed') return;
    if (current['status'] != 'processing') {
      throw StateError('Treatment request cannot be completed');
    }
    tx.update(document, {
      'status': 'confirmed',
      'result': {'quantity': quantity},
      'resolvedAt': FieldValue.serverTimestamp(),
    });
  });

  @override
  Future<void> closeTreatmentWithoutConsumption(FamilyRequestAddress address) =>
      firestore.runTransaction((tx) async {
        final document = _document(address);
        final current = (await tx.get(document)).data();
        if (current?['type'] != 'treatment') {
          throw const TreatmentRequestClosed();
        }
        if (current?['status'] == 'rejected') return;
        if (current?['status'] != 'pending') {
          throw const TreatmentRequestClosed();
        }
        tx.update(document, {
          'status': 'rejected',
          'resolvedAt': FieldValue.serverTimestamp(),
        });
      });

  @override
  Future<void> answerDecision(
    FamilyRequestAddress address,
    MealDecisionRequestResult answer,
  ) {
    final values = answer.answer.remoteResponse(answer.minutes, answer.message);
    if (values == null) throw ArgumentError('Invalid meal decision');
    return _resolveDecision(
      address,
      FamilyRequestStatus.answered,
      result: {
        'answer': values['type'],
        'message': values['message'],
        'minutes': values['minutes'],
      },
    );
  }

  @override
  Future<void> rejectDecision(FamilyRequestAddress address) =>
      _resolveDecision(address, FamilyRequestStatus.rejected);

  Future<void> _resolveDecision(
    FamilyRequestAddress address,
    FamilyRequestStatus status, {
    Map<String, Object?>? result,
  }) async {
    final uid = _signedInUid();
    if (uid == null) throw StateError('Family consent required');
    await firestore.runTransaction((tx) async {
      if (!await _allowsDecisionResponse(uid)) {
        throw StateError('Family consent required');
      }
      final document = _document(address);
      final previous = (await tx.get(document)).data();
      if (previous == null || previous['type'] != 'mealDecision') {
        throw StateError('Meal decision request unavailable');
      }
      if (previous['status'] == status.name) {
        final prior = previous['result'] as Map?;
        if (result == null && prior == null ||
            result != null &&
                prior?.length == result.length &&
                result.entries.every(
                  (entry) => prior?[entry.key] == entry.value,
                )) {
          return;
        }
      }
      if (previous['status'] != 'pending') {
        throw StateError('Meal decision request was already resolved');
      }
      final eligible = previous['eligibleCaregiverKeys'];
      final assignOnRejection =
          status == FamilyRequestStatus.rejected &&
          previous['claimedByUid'] == null &&
          eligible is List &&
          eligible.length == 1;
      if (!await _allowsDecisionResponse(uid)) {
        throw StateError('Family consent required');
      }
      tx.update(document, {
        'status': status.name,
        'resolvedAt': FieldValue.serverTimestamp(),
        if (assignOnRejection) ...{
          'claimedByUid': previous['recipientUid'],
          'claimedByEpoch': previous['recipientEpoch'],
        },
        if (result != null) 'result': result,
      });
      tx.set(
        firestore.doc(
          'familyNotificationEvents/decision-response:${address.familyId}:${address.requestId}',
        ),
        {
          'type': 'decisionResponse',
          'familyId': address.familyId,
          'requestId': address.requestId,
        },
      );
    });
  }

  @override
  Future<DateTime> reserveDecisionAcceptance(
    FamilyRequestAddress address, {
    required String operationId,
  }) async {
    final document = _document(address);
    await firestore.runTransaction((tx) async {
      final previous = (await tx.get(document)).data();
      if (previous == null ||
          previous['type'] != 'mealDecision' ||
          (previous['status'] != 'answered' &&
              !(previous['status'] == 'processing' &&
                  previous['processingId'] == operationId))) {
        throw StateError('Meal decision cannot be accepted');
      }
      tx.update(document, {
        'status': 'processing',
        'processingId': operationId,
        'processingAt': FieldValue.serverTimestamp(),
      });
    });
    final current = (await document.get(
      const GetOptions(source: Source.server),
    )).data();
    if (current?['status'] != 'processing' ||
        current?['processingId'] != operationId) {
      throw StateError('Meal decision reservation changed');
    }
    return (current!['processingAt'] as Timestamp).toDate();
  }

  @override
  Future<void> finishDecisionAcceptance(
    FamilyRequestAddress address, {
    required String operationId,
  }) => firestore.runTransaction((tx) async {
    final document = _document(address);
    final previous = (await tx.get(document)).data();
    if (previous == null ||
        previous['type'] != 'mealDecision' ||
        previous['processingId'] != operationId) {
      throw StateError('Meal decision reservation changed');
    }
    if (previous['status'] == 'accepted') return;
    if (previous['status'] != 'processing') {
      throw StateError('Meal decision cannot be completed');
    }
    tx.update(document, {
      'status': 'accepted',
      'resolvedAt': FieldValue.serverTimestamp(),
    });
  });

  Query<Map<String, dynamic>> decisionInbox(
    String familyId, {
    required FamilyRequestParticipant member,
    required bool child,
  }) {
    final requests = firestore.collection('families/$familyId/requests');
    final scoped = child
        ? requests
              .where('type', isEqualTo: 'mealDecision')
              .where('senderUid', isEqualTo: member.uid)
              .where('senderEpoch', isEqualTo: member.epoch)
        : requests.where(
            Filter.and(
              Filter('type', isEqualTo: 'mealDecision'),
              Filter.or(
                Filter.and(
                  Filter('recipientUid', isEqualTo: member.uid),
                  Filter('recipientEpoch', isEqualTo: member.epoch),
                ),
                Filter(
                  'eligibleCaregiverKeys',
                  arrayContains: '${member.uid}:${member.epoch}',
                ),
              ),
            ),
          );
    return scoped.orderBy('createdAt', descending: true).limit(50);
  }

  Future<void> assignDecision(
    FamilyRequestAddress address, {
    required String uid,
    String? delegateTo,
  }) => firestore.runTransaction((tx) async {
    final document = _document(address);
    final row = (await tx.get(document)).data();
    if (row == null ||
        row['status'] != 'pending' ||
        !(row['expiresAt'] as Timestamp).toDate().isAfter(DateTime.now())) {
      throw StateError('Meal decision request is no longer open');
    }
    final keys = (row['eligibleCaregiverKeys'] as List?)?.cast<String>();
    if (keys == null) {
      if (delegateTo == null && row['recipientUid'] == uid) return;
      throw StateError('Meal decision cannot be transferred');
    }
    final current = row['claimedByUid'];
    if (delegateTo == null && current == uid) return;
    if (delegateTo == null
        ? current != null
        : current != uid || delegateTo == uid) {
      throw StateError(
        'Meal decision was already claimed by another caregiver',
      );
    }
    final target = delegateTo ?? uid;
    final key = keys.where((key) => key.startsWith('$target:')).firstOrNull;
    if (key == null) throw StateError('Caregiver is unavailable');
    tx.update(document, {
      'claimedByUid': target,
      'claimedByEpoch': key.substring(target.length + 1),
      if (delegateTo != null) 'handoverFromUid': uid,
      if (row.containsKey('decisionPresence'))
        'decisionPresence': FieldValue.delete(),
    });
  });

  Future<void> updateDecisionPresence(
    FamilyRequestAddress address, {
    required String uid,
    required String stage,
    required bool present,
  }) => firestore.runTransaction((tx) async {
    final document = _document(address);
    final row = (await tx.get(document)).data();
    final claimant =
        row?[row.containsKey('eligibleCaregiverKeys')
            ? 'claimedByUid'
            : 'recipientUid'];
    if (row?['status'] != 'pending' || claimant != uid) {
      throw StateError('Only the assigned caregiver can publish presence');
    }
    tx.update(document, {
      'decisionPresence': {
        'uid': uid,
        'stage': stage,
        'present': present,
        'updatedAt': FieldValue.serverTimestamp(),
      },
    });
  });

  List<FamilyRequest> decodeDecisionInbox(
    String familyId,
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) => [
    for (final document in snapshot.docs)
      _decode((familyId: familyId, requestId: document.id), document.data()),
  ];

  String decisionAcceptanceToken(FamilyRequestAddress address, String uid) =>
      sha256
          .convert(utf8.encode('${address.familyId}:${address.requestId}:$uid'))
          .toString();

  Future<void> endDecision(
    FamilyRequestAddress address, {
    String? operationId,
  }) => firestore.runTransaction((tx) async {
    final document = _document(address);
    final previous = (await tx.get(document)).data();
    if (previous == null || previous['type'] != 'mealDecision') {
      throw StateError('Meal decision request unavailable');
    }
    if (previous['status'] == 'expired' || previous['status'] == 'rejected') {
      return;
    }
    if (operationId != null &&
        (previous['status'] != 'processing' ||
            previous['processingId'] != operationId)) {
      throw StateError('Meal decision reservation changed');
    }
    tx.update(document, {
      'status': 'expired',
      'resolvedAt': FieldValue.serverTimestamp(),
    });
  });

  @override
  Future<void> create({
    required FamilyRequestAddress address,
    required FamilyRequestParticipant sender,
    required FamilyRequestParticipant recipient,
    required DateTime expiresAt,
    required FamilyRequestDetails details,
    required FamilyRequestChatDelivery delivery,
    List<String> eligibleCaregiverKeys = const [],
    Future<bool> Function()? permitted,
  }) async {
    final document = _document(address);
    final (type, payload) = switch (details) {
      TreatmentRequestDetails value => (
        'treatment',
        {
          'foodName': value.foodName,
          'quantity': value.quantity,
          'unit': value.unit,
          'carbohydrates': value.carbohydrates,
          if (value.gramsPerUnit != null) 'gramsPerUnit': value.gramsPerUnit,
          if (value.carbsPerUnit != null) 'carbsPerUnit': value.carbsPerUnit,
          if (value.ingredientMirrorId != null)
            'ingredientMirrorId': value.ingredientMirrorId,
        },
      ),
      MealDecisionRequestDetails value => (
        'mealDecision',
        {
          'mealMirrorId': value.mealMirrorId,
          'mealName': value.mealName,
          'mealId': value.mealId,
          'sourceId': value.sourceId,
          if (value.mealChangeToken != null)
            'mealChangeToken': value.mealChangeToken,
          if (value.mirrorConsentRevision != null)
            'mirrorConsentRevision': value.mirrorConsentRevision,
          'timeoutFallback': value.timeoutFallback,
          'allowManualDecision': value.allowManualDecision,
          if (value.advisorSuggestion != null)
            'advisorSuggestion': value.advisorSuggestion,
        },
      ),
    };
    final chatWriter = FirestoreFamilyChatWriter(firestore);
    await firestore.runTransaction((transaction) async {
      if (await permitted?.call() == false) {
        throw StateError('Family request unavailable');
      }
      final previous = (await transaction.get(document)).data();
      if (previous != null) {
        final oldDetails = previous['details'] as Map;
        if (previous['type'] == type &&
            previous['senderUid'] == sender.uid &&
            previous['senderEpoch'] == sender.epoch &&
            previous['recipientUid'] == recipient.uid &&
            previous['recipientEpoch'] == recipient.epoch &&
            previous['expiresAt'] == Timestamp.fromDate(expiresAt) &&
            oldDetails.length == payload.length &&
            payload.entries.every(
              (entry) => oldDetails[entry.key] == entry.value,
            )) {
          return;
        }
        throw StateError('Request ID already exists');
      }
      final family = firestore.doc('families/${address.familyId}');
      final roster = (await transaction.get(family)).data();
      final participantUids = (roster?['memberUids'] as List?)?.cast<String>();
      if (participantUids == null || !participantUids.contains(recipient.uid)) {
        throw StateError('Family request recipient changed');
      }
      final senderMember = (await transaction.get(
        family.collection('members').doc(sender.uid),
      )).data();
      final participants = <String, String>{recipient.uid: recipient.epoch};
      for (final uid in participantUids) {
        if (uid == sender.uid || uid == recipient.uid) continue;
        final profile = (await transaction.get(
          family.collection('chatProfiles').doc(uid),
        )).data();
        if (profile?['enabled'] != false && profile?['epoch'] is String) {
          participants[uid] = profile!['epoch'] as String;
        }
      }
      if (await permitted?.call() == false) {
        throw StateError('Family request unavailable');
      }
      transaction.set(document, {
        'type': type,
        'senderUid': sender.uid,
        'senderEpoch': sender.epoch,
        'recipientUid': recipient.uid,
        'recipientEpoch': recipient.epoch,
        'createdAt': FieldValue.serverTimestamp(),
        'expiresAt': Timestamp.fromDate(expiresAt),
        'status': FamilyRequestStatus.pending.name,
        'details': payload,
        if (eligibleCaregiverKeys.isNotEmpty)
          'eligibleCaregiverKeys': eligibleCaregiverKeys,
      });
      chatWriter.stageRequest(
        transaction,
        familyId: address.familyId,
        requestId: address.requestId,
        senderUid: sender.uid,
        senderEpoch: sender.epoch,
        senderDisplayName: senderMember?['displayName'] as String? ?? '',
        familyParticipants: participants,
        accountOffGeneration: delivery.accountOffGeneration,
        familyOffGeneration: delivery.familyOffGeneration,
      );
    });
    chatWriter.initializeRetention(
      uid: sender.uid,
      familyId: address.familyId,
      conversationId: 'family',
      messageId: 'request_${address.requestId}',
    );
  }

  FamilyRequest _decode(
    FamilyRequestAddress address,
    Map<String, dynamic> data,
  ) {
    final details = data['details'] as Map;
    final type = data['type'];
    final result = data['result'] as Map?;
    final presence = data['decisionPresence'] as Map?;
    return FamilyRequest(
      address: address,
      sender: (
        uid: data['senderUid'] as String,
        epoch: data['senderEpoch'] as String,
      ),
      recipient: (
        uid: data['recipientUid'] as String,
        epoch: data['recipientEpoch'] as String,
      ),
      createdAt: (data['createdAt'] as Timestamp).toDate(),
      expiresAt: (data['expiresAt'] as Timestamp).toDate(),
      resolvedAt: (data['resolvedAt'] as Timestamp?)?.toDate(),
      processingAt: (data['processingAt'] as Timestamp?)?.toDate(),
      eligibleCaregiverKeys:
          (data['eligibleCaregiverKeys'] as List?)?.cast<String>() ?? const [],
      claimedByUid: data['claimedByUid'] as String?,
      handoverFromUid: data['handoverFromUid'] as String?,
      decisionPresence: presence == null
          ? null
          : (
              uid: presence['uid'] as String,
              stage: presence['stage'] as String,
              present: presence['present'] as bool,
              updatedAt: (presence['updatedAt'] as Timestamp).toDate(),
            ),
      status: FamilyRequestStatus.values.byName(data['status'] as String),
      details: switch (type) {
        'treatment' => TreatmentRequestDetails(
          foodName: details['foodName'] as String,
          quantity: (details['quantity'] as num).toDouble(),
          unit: details['unit'] as String,
          carbohydrates: (details['carbohydrates'] as num).toDouble(),
          ingredientMirrorId: details['ingredientMirrorId'] as String?,
          gramsPerUnit: (details['gramsPerUnit'] as num?)?.toDouble(),
          carbsPerUnit: (details['carbsPerUnit'] as num?)?.toDouble(),
        ),
        'mealDecision' => MealDecisionRequestDetails(
          mealMirrorId: details['mealMirrorId'] as String,
          mealName: details['mealName'] as String,
          mealId: details['mealId'] as int,
          sourceId: details['sourceId'] as String,
          mealChangeToken: details['mealChangeToken'] as String?,
          mirrorConsentRevision: details['mirrorConsentRevision'] as int?,
          timeoutFallback: details['timeoutFallback'] as String? ?? 'app',
          allowManualDecision: details['allowManualDecision'] as bool? ?? true,
          advisorSuggestion: (details['advisorSuggestion'] as Map?)
              ?.cast<String, Object?>(),
        ),
        _ => throw FormatException('Unknown family request type: $type'),
      },
      result: switch ((type, result)) {
        (_, null) => null,
        ('treatment', final Map data) => TreatmentRequestResult(
          quantity: (data['quantity'] as num).toDouble(),
        ),
        ('mealDecision', final Map data) => MealDecisionRequestResult(
          answer: MealDecisionAnswer.values.byName(data['answer'] as String),
          message: data['message'] as String,
          minutes: data['minutes'] as int?,
        ),
        _ => throw FormatException('Unknown family request result: $type'),
      },
    );
  }
}
