import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import '../../../common/backend/authenticated_callable_transport.dart';

class FirestoreFamilyChatHistory {
  const FirestoreFamilyChatHistory(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  Future<Map<String, dynamic>> clear({
    required String uid,
    required Map<String, Object?> intent,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    final family = intent['familyId'] as String;
    final epoch = intent['epoch'] as String;
    final operation = intent['operationId'] as String;
    final expected = intent['expectedGeneration'] as int;
    final hash = sha256.convert(utf8.encode('$uid:$operation'));
    final preferences = firestore.collection('familyChatAccounts').doc(uid);
    final receipt = firestore.doc(
      'families/$family/chatOperationReceipts/clear_$hash',
    );
    const conflict = CallableFailure(
      'already-exists',
      rejectionCode: 'already-exists',
    );
    Future<void> checkIdentity() async {
      if (!await allowRequest() || currentUid() != uid) {
        throw const CallableFailure('cancelled');
      }
    }

    try {
      return await firestore.runTransaction((transaction) async {
        await checkIdentity();
        final previousReceipt = (await transaction.get(receipt)).data();
        if (previousReceipt != null) {
          if (previousReceipt['uid'] != uid ||
              previousReceipt['epoch'] != epoch ||
              previousReceipt['expectedGeneration'] != expected) {
            throw conflict;
          }
          await checkIdentity();
          return {'generation': previousReceipt['generation'] as int};
        }
        final account = (await transaction.get(preferences)).data();
        final sameHistory =
            account?['historyFamilyId'] == family &&
            account?['historyEpoch'] == epoch;
        final generation = sameHistory
            ? (account!['historyGeneration'] as int? ?? 0)
            : 0;
        if (generation != expected) throw conflict;
        await checkIdentity();
        final next = generation + 1;
        transaction.set(preferences, {
          'historyFamilyId': family,
          'historyEpoch': epoch,
          'historyGeneration': next,
          'historyClearedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        transaction.set(receipt, {
          'uid': uid,
          'epoch': epoch,
          'operationId': operation,
          'expectedGeneration': generation,
          'generation': next,
          'deleteAfter': Timestamp.fromMillisecondsSinceEpoch(
            serverNow + Duration.millisecondsPerDay,
          ),
        });
        return {'generation': next};
      });
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }
}
