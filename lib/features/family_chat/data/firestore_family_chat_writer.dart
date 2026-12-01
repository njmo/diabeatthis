import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/family_chat_conversation_id.dart';
import '../domain/family_chat_retention_cycle.dart';
import 'family_chat_database_provider.dart';

final familyChatWriterProvider = Provider<FirestoreFamilyChatWriter?>((ref) {
  final firestore = ref.watch(familyChatDatabaseProvider);
  return firestore == null ? null : FirestoreFamilyChatWriter(firestore);
});

/// A Firestore write can enter the SDK queue while the phone is offline.
class FirestoreFamilyChatWriter {
  const FirestoreFamilyChatWriter(this.firestore);

  final FirebaseFirestore firestore;

  CollectionReference<Map<String, dynamic>> _messages(
    String familyId,
    String conversationId,
  ) => firestore.collection('families/$familyId/chat/$conversationId/messages');

  String allocateId(String familyId) => _messages(familyId, 'family').doc().id;

  CollectionReference<Map<String, dynamic>> _retentionQueue(
    String familyId,
    String uid,
  ) => firestore.collection(
    'families/$familyId/chatRetentionQueue/$uid/pending',
  );

  static String childUid(Map<String, dynamic> config) =>
      (config['members'] as List).cast<Map>().firstWhere(
            (member) => member['role'] == 'child',
          )['uid']
          as String;

  static String displayName(String uid, Map<String, dynamic> config) =>
      (config['members'] as List).cast<Map>().firstWhere(
            (member) => member['uid'] == uid,
          )['displayName']
          as String? ??
      '';

  static Map<String, String> eligibleParticipants(
    Map<String, dynamic> config,
  ) => {
    for (final entry in (config['members'] as List).cast<Map>())
      if (entry['enabled'] != false && entry['epoch'] is String)
        entry['uid'] as String: entry['epoch'] as String,
  };

  Future<void> send({
    required String uid,
    required String familyId,
    required String messageId,
    required String targetUid,
    required String childUid,
    required String senderDisplayName,
    required Map<String, String> eligibleParticipants,
    required int accountOffGeneration,
    required int familyOffGeneration,
    required String text,
    required String kind,
    required List<String> answers,
    String? replyTo,
    int? answerIndex,
    String? requestId,
  }) async {
    final batch = firestore.batch();
    _stage(
      (document, data) => batch.set(document, data),
      uid: uid,
      familyId: familyId,
      messageId: messageId,
      targetUid: targetUid,
      childUid: childUid,
      senderDisplayName: senderDisplayName,
      eligibleParticipants: eligibleParticipants,
      accountOffGeneration: accountOffGeneration,
      familyOffGeneration: familyOffGeneration,
      text: text,
      kind: kind,
      answers: answers,
      replyTo: replyTo,
      answerIndex: answerIndex,
      requestId: requestId,
    );
    await batch.commit();
    initializeRetention(
      uid: uid,
      familyId: familyId,
      conversationId: familyChatConversationId(uid, targetUid, childUid),
      messageId: messageId,
    );
  }

  void initializeRetention({
    required String uid,
    required String familyId,
    required String conversationId,
    required String messageId,
  }) => unawaited(_completeRetention(uid, familyId, conversationId, messageId));

  Future<void> resumeRetention(
    String uid,
    String familyId, {
    required bool Function() isCurrent,
  }) async {
    try {
      final queue = _retentionQueue(familyId, uid);
      QueryDocumentSnapshot<Map<String, dynamic>>? last;
      while (isCurrent()) {
        final query = queue.orderBy(FieldPath.documentId).limit(20);
        final snapshot =
            await (last == null ? query : query.startAfterDocument(last)).get(
              const GetOptions(source: Source.server),
            );
        if (snapshot.docs.isEmpty) return;
        for (final item in snapshot.docs) {
          if (!isCurrent()) return;
          await _completeRetention(
            uid,
            familyId,
            item.data()['conversationId'] as String,
            item.id,
          );
        }
        last = snapshot.docs.last;
      }
    } on FirebaseException catch (error) {
      developer.log(
        'Could not resume message retention: ${error.code}',
        name: 'family_chat',
      );
    }
  }

  Future<void> _completeRetention(
    String uid,
    String familyId,
    String conversationId,
    String messageId,
  ) async {
    final family = firestore.collection('families').doc(familyId);
    final message = _messages(familyId, conversationId).doc(messageId);
    final reference = family
        .collection(
          conversationId == 'family'
              ? 'chatRetentionRefs'
              : 'privateChatMessageRefs',
        )
        .doc(messageId);
    final pending = _retentionQueue(familyId, uid).doc(messageId);
    await firestore
        .runTransaction((transaction) async {
          if (!(await transaction.get(pending)).exists) return;
          final saved = (await transaction.get(message)).data();
          final created = saved?['createdAt'];
          if (created is! Timestamp || saved?['retentionDeleteAfter'] != null) {
            transaction.delete(pending);
            return;
          }
          final policy = (await transaction.get(
            family.collection('chatConfig').doc('current'),
          )).data();
          final anchor = policy?['cycleStartedAt'];
          final deadline = familyChatMessageDeadline({
            'retention': policy?['retention'] ?? 'week',
            'cycleStartedAt': anchor is Timestamp
                ? anchor.millisecondsSinceEpoch
                : null,
          }, created.millisecondsSinceEpoch);
          if (deadline == null) {
            transaction.delete(pending);
            return;
          }
          final ttl = {
            'retentionDeleteAfter': Timestamp.fromMillisecondsSinceEpoch(
              deadline,
            ),
          };
          transaction.update(message, ttl);
          transaction.update(reference, ttl);
          transaction.delete(pending);
        })
        .catchError((Object error, StackTrace stack) async {
          if (error is FirebaseException && error.code == 'permission-denied') {
            final cleanup = firestore.batch();
            cleanup.delete(message);
            cleanup.delete(reference);
            cleanup.delete(pending);
            try {
              await cleanup.commit();
              return;
            } on FirebaseException catch (cleanupError) {
              if (cleanupError.code != 'permission-denied') {
                developer.log(
                  'Could not remove expired pending message: ${cleanupError.code}',
                  name: 'family_chat',
                );
              }
            }
          }
          developer.log(
            'Could not initialize message retention',
            name: 'family_chat',
            error: error is FirebaseException ? error.code : error.runtimeType,
            stackTrace: stack,
          );
        });
  }

  void stageRequest(
    Transaction transaction, {
    required String familyId,
    required String requestId,
    required String senderUid,
    required String senderEpoch,
    required String senderDisplayName,
    required Map<String, String> familyParticipants,
    required int accountOffGeneration,
    required int familyOffGeneration,
  }) => _stage(
    (document, data) => transaction.set(document, data),
    uid: senderUid,
    familyId: familyId,
    messageId: 'request_$requestId',
    targetUid: 'family',
    childUid: senderUid,
    senderDisplayName: senderDisplayName,
    eligibleParticipants: {...familyParticipants, senderUid: senderEpoch},
    accountOffGeneration: accountOffGeneration,
    familyOffGeneration: familyOffGeneration,
    text: '',
    kind: 'familyRequest',
    answers: const [],
    requestId: requestId,
  );

  void _stage(
    void Function(DocumentReference<Map<String, dynamic>>, Map<String, dynamic>)
    set, {
    required String uid,
    required String familyId,
    required String messageId,
    required String targetUid,
    required String childUid,
    required String senderDisplayName,
    required Map<String, String> eligibleParticipants,
    required int accountOffGeneration,
    required int familyOffGeneration,
    required String text,
    required String kind,
    required List<String> answers,
    String? replyTo,
    int? answerIndex,
    String? requestId,
  }) {
    final isRequest = kind == 'familyRequest';
    if (isRequest != (requestId != null) ||
        (isRequest &&
            (replyTo != null ||
                answerIndex != null ||
                answers.isNotEmpty ||
                messageId != 'request_$requestId'))) {
      throw ArgumentError('Invalid family request reference');
    }
    final recipients = {
      for (final entry in eligibleParticipants.entries)
        if (entry.key != uid &&
            (targetUid == 'family' || targetUid == entry.key))
          entry.key: entry.value,
    };
    final ownEpoch = eligibleParticipants[uid];
    if (ownEpoch == null ||
        recipients.isEmpty ||
        !const {'text', 'question', 'answer', 'familyRequest'}.contains(kind)) {
      throw StateError('Chat destination is unavailable');
    }
    final participants = {uid: ownEpoch, ...recipients};
    final conversationId = familyChatConversationId(uid, targetUid, childUid);
    final audience = [
      for (final participant in participants.entries)
        sha256
            .convert(utf8.encode('${participant.key}:${participant.value}'))
            .toString(),
    ];
    set(_messages(familyId, conversationId).doc(messageId), {
      'createdAt': FieldValue.serverTimestamp(),
      'senderUid': uid,
      if (conversationId == 'family') 'senderDisplayName': senderDisplayName,
      'targetUid': targetUid,
      'conversationId': conversationId,
      if (conversationId != 'family')
        'caregiverEpoch': participants[conversationId],
      'participants': participants,
      'audience': audience,
      'unreadAudience': audience.skip(1).toList(),
      'receipts': {
        for (final recipient in recipients.keys)
          recipient: {'deliveredAt': null, 'readAt': null},
      },
      'kind': kind,
      'text': isRequest ? '' : text.trim(),
      if (requestId != null) 'requestId': requestId,
      'answers': answers,
      'replyTo': replyTo,
      if (answerIndex != null) 'answerIndex': answerIndex,
      'accountOffGeneration': accountOffGeneration,
      'familyOffGeneration': familyOffGeneration,
    });
    if (targetUid != 'family') {
      set(
        firestore.doc('families/$familyId/privateChatMessageRefs/$messageId'),
        {
          'conversationId': conversationId,
          'audience': audience,
          'participants': participants,
          'createdAt': FieldValue.serverTimestamp(),
        },
      );
    } else {
      set(firestore.doc('families/$familyId/chatRetentionRefs/$messageId'), {
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    set(firestore.doc('familyNotificationEvents/chat:$familyId:$messageId'), {
      'type': 'chat',
      'familyId': familyId,
      'messageId': messageId,
      'senderUid': uid,
      'conversationId': conversationId,
    });
    set(_retentionQueue(familyId, uid).doc(messageId), {
      'conversationId': conversationId,
    });
  }
}
