import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import '../../../common/backend/authenticated_callable_transport.dart';

class FirestoreFamilyChatReceipts {
  const FirestoreFamilyChatReceipts(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  Future<Map<String, dynamic>> acknowledge({
    required String uid,
    required String familyId,
    required String epoch,
    required List<Map<String, Object?>> items,
    required Future<bool> Function() allowRequest,
  }) async {
    final family = firestore.collection('families').doc(familyId);
    final owner = sha256.convert(utf8.encode('$uid:$epoch')).toString();
    final acknowledged = <String>[];
    final ignored = <String>[];
    for (final item in items) {
      final id = item['messageId'] as String;
      final read = item['read'] as bool;
      final conversationId = item['conversationId'] as String?;
      if (conversationId == null) {
        ignored.add(id);
        continue;
      }
      final message = family
          .collection('chat/$conversationId/messages')
          .doc(id);
      final index = family
          .collection('chatInboxes')
          .doc(owner)
          .collection('chatMessageIndex')
          .doc(id);
      try {
        final visible = await firestore.runTransaction((transaction) async {
          if (!await allowRequest() || currentUid() != uid) {
            throw const CallableFailure('cancelled');
          }
          final Map<String, dynamic>? row;
          try {
            row = (await transaction.get(message)).data();
          } on FirebaseException catch (error) {
            if (error.code == 'permission-denied') return false;
            rethrow;
          }
          if (row == null || row['conversationId'] != conversationId) {
            return false;
          }
          final receipt = (row['receipts'] as Map?)?[uid] as Map?;
          if (receipt == null) return false;
          if (!await allowRequest() || currentUid() != uid) {
            throw const CallableFailure('cancelled');
          }
          final addDelivery = receipt['deliveredAt'] == null;
          final addRead = read && receipt['readAt'] == null;
          if (!addDelivery && !addRead) return true;
          transaction.update(message, {
            if (addDelivery)
              FieldPath(['receipts', uid, 'deliveredAt']):
                  FieldValue.serverTimestamp(),
            if (addRead)
              FieldPath(['receipts', uid, 'readAt']):
                  FieldValue.serverTimestamp(),
            if (addRead && row['createdAt'] is Timestamp)
              'unreadAudience': FieldValue.arrayRemove([owner]),
          });
          if (addRead && row['createdAt'] is! Timestamp) {
            transaction.update(index, {'unread': false});
          }
          final sender = row['senderUid'] as String;
          final senderEpoch = (row['participants'] as Map)[sender] as String;
          final senderOwner = sha256.convert(
            utf8.encode('$sender:$senderEpoch'),
          );
          transaction.set(
            family.collection('chatInboxes').doc(senderOwner.toString()),
            {
              'receiptMessageId': id,
              'receiptConversationId': conversationId,
              'receiptVersion': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true),
          );
          return true;
        });
        (visible ? acknowledged : ignored).add(id);
      } on FirebaseException catch (error) {
        throw CallableFailure(error.code);
      }
    }
    return {'acknowledged': acknowledged, 'ignored': ignored};
  }
}
