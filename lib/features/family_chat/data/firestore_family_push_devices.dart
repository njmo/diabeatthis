import 'package:cloud_firestore/cloud_firestore.dart';

enum FamilyPushChannel { chat, decision, glucose }

class FirestoreFamilyPushDevices {
  const FirestoreFamilyPushDevices(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  static final _signingOut = <String>{};

  Future<void> withRegistrationPaused(
    String uid,
    Future<void> Function() action,
  ) async {
    if (!_signingOut.add(uid)) {
      throw StateError('Family sign-out already in progress');
    }
    try {
      await action();
    } finally {
      _signingOut.remove(uid);
    }
  }

  Future<void> revokeInstallation(String uid, String installationId) =>
      firestore.runTransaction((transaction) async {
        if (currentUid() != uid) throw StateError('Family account changed');
        final records = await _readSlots(transaction, uid);
        if (currentUid() != uid) throw StateError('Family account changed');
        for (final record in records) {
          if (record.data()?['installationId'] == installationId) {
            transaction.delete(record.reference);
          }
        }
      });

  Future<List<DocumentSnapshot<Map<String, dynamic>>>> _readSlots(
    Transaction transaction,
    String uid,
  ) async {
    final slots = firestore.collection('familyPushDevices/$uid/slots');
    return [
      for (var slot = 0; slot < 10; slot++)
        await transaction.get(slots.doc('$slot')),
    ];
  }

  /// True if the requested registration was committed, or disabling an absent
  /// installation is already satisfied. False if superseded by a newer counter.
  Future<bool> setRegistration({
    required FamilyPushChannel channel,
    required String uid,
    required String installationId,
    required int counter,
    required String? token,
    required bool enabled,
    bool supportsMessageReference = false,
    int? glucoseAppleFallbackUntil,
    String? familyId,
    String? epoch,
  }) => firestore.runTransaction((transaction) async {
    if (enabled && (token == null || token.isEmpty)) {
      throw ArgumentError('Enabling notifications requires an FCM token');
    }
    void requireAccount() {
      if (currentUid() != uid || _signingOut.contains(uid)) {
        throw StateError('Family account changed or is signing out');
      }
    }

    requireAccount();
    final records = await _readSlots(transaction, uid);
    requireAccount();
    final existing = records
        .where((record) => record.data()?['installationId'] == installationId)
        .firstOrNull;
    final previous = existing?.data();
    final selectedCounter = '${channel.name}Counter';
    if ((previous?[selectedCounter] as int? ?? 0) >= counter) return false;
    if (!enabled && existing == null) return true;

    final sameScope =
        !enabled ||
        previous?['familyId'] == familyId && previous?['epoch'] == epoch;
    final chatPush = channel == FamilyPushChannel.chat
        ? enabled
        : sameScope && previous?['chatPush'] == true;
    final decisionPush = channel == FamilyPushChannel.decision
        ? enabled
        : sameScope && previous?['decisionPush'] == true;
    final glucosePush = channel == FamilyPushChannel.glucose
        ? enabled
        : sameScope && previous?['glucosePush'] == true;
    final int? appleFallbackUntil;
    if (channel == FamilyPushChannel.glucose) {
      appleFallbackUntil = glucoseAppleFallbackUntil;
    } else {
      appleFallbackUntil = sameScope
          ? (previous?['glucoseAppleFallbackUntil'] as int?)
          : null;
    }
    final slot =
        existing ??
        records.where((record) => !record.exists).firstOrNull ??
        records.where((record) {
          final binding = record.data();
          return binding?['familyId'] != familyId || binding?['epoch'] != epoch;
        }).firstOrNull;
    if (slot == null) throw StateError('Family device limit reached');
    final previousTokenCounter = previous?['tokenCounter'] as int? ?? 0;
    final replaceToken = enabled && counter >= previousTokenCounter;
    transaction.set(slot.reference, {
      'familyId': enabled ? familyId : previous!['familyId'],
      'epoch': enabled ? epoch : previous!['epoch'],
      'token': replaceToken ? token : previous!['token'],
      'installationId': installationId,
      'counter': (previous?['counter'] as int? ?? 0) + 1,
      'chatCounter': channel == FamilyPushChannel.chat
          ? counter
          : previous?['chatCounter'] ?? 0,
      'decisionCounter': channel == FamilyPushChannel.decision
          ? counter
          : previous?['decisionCounter'] ?? 0,
      'glucoseCounter': channel == FamilyPushChannel.glucose
          ? counter
          : previous?['glucoseCounter'] ?? 0,
      'glucosePush': glucosePush,
      if (glucosePush && appleFallbackUntil != null)
        'glucoseAppleFallbackUntil': appleFallbackUntil,
      'tokenCounter': replaceToken ? counter : previousTokenCounter,
      'updatedAt': FieldValue.serverTimestamp(),
      'chatPush': chatPush,
      'decisionPush': decisionPush,
      'conversationPush': chatPush,
      'messageReferencePush':
          chatPush &&
          (channel == FamilyPushChannel.chat
              ? supportsMessageReference
              : previous?['messageReferencePush'] == true),
    });
    return true;
  });
}
