import 'package:cloud_firestore/cloud_firestore.dart';

import '../domain/family_chat_retention_cycle.dart';

Future<void> resumeFirestoreChatRetention({
  required FirebaseFirestore firestore,
  required String familyId,
  required String uid,
  required bool Function() isCurrent,
}) async {
  const server = GetOptions(source: Source.server);
  const phases = [
    'deleteFamily',
    'deletePrivate',
    'updateFamily',
    'updatePrivate',
    'done',
  ];
  final family = firestore.collection('families').doc(familyId);
  final progress = family.collection('chatRetentionProgress').doc('current');
  final policyRef = family.collection('chatConfig').doc('current');
  var job = (await progress.get(server)).data();
  if (job == null || job['phase'] == 'done' || !isCurrent()) return;
  final clock = firestore.collection('familyChatServerTime').doc(uid);
  Future<int?> readServerTime() async {
    await clock.set({'at': FieldValue.serverTimestamp()});
    final timestamp = (await clock.get(server)).data()?['at'];
    return timestamp is Timestamp ? timestamp.millisecondsSinceEpoch : null;
  }

  final startedAt = await readServerTime();
  if (startedAt == null || !isCurrent()) return;
  var now = startedAt;
  final policy = (await policyRef.get(server)).data();
  if (policy == null || policy['revision'] != job['revision']) return;
  final anchor = policy['cycleStartedAt'];
  final cyclePolicy = {
    ...policy,
    'cycleStartedAt': anchor is Timestamp
        ? anchor.millisecondsSinceEpoch
        : null,
  };
  int? deadlineFor(Map<String, dynamic> reference) => familyChatMessageDeadline(
    cyclePolicy,
    (reference['createdAt'] as Timestamp).millisecondsSinceEpoch,
  );
  final width = familyChatCycleWidth(cyclePolicy);
  final floor = familyChatRetiredBefore(cyclePolicy, startedAt);
  final rollingFloor = width == null ? 0 : startedAt - width + 1;
  final boundary = Timestamp.fromMillisecondsSinceEpoch(
    floor > rollingFloor ? floor : rollingFloor,
  );

  while (job != null && isCurrent()) {
    final current = job;
    final phase = phases.indexOf(current['phase'] as String? ?? '');
    if (phase < 0 || phase == phases.length - 1) return;
    final deleting = phase < 2;
    final group = phase.isEven;
    final references = family.collection(
      group ? 'chatRetentionRefs' : 'privateChatMessageRefs',
    );
    var query =
        (deleting
                ? references.where('createdAt', isLessThan: boundary)
                : references.where(
                    'createdAt',
                    isGreaterThanOrEqualTo: boundary,
                  ))
            .orderBy('createdAt')
            .orderBy(FieldPath.documentId)
            .limit(4);
    if (current['cursor'] != null) {
      query = query.startAfter([current['cursorCreatedAt'], current['cursor']]);
    }
    final page = (await query.get(server)).docs;
    final last = page.lastOrNull;
    final next = {
      'revision': current['revision'],
      'phase': last == null ? phases[phase + 1] : phases[phase],
      'cursor': last?.id,
      'cursorCreatedAt': last?.data()['createdAt'],
    };
    Future<bool> commitPage() => firestore.runTransaction((transaction) async {
      if (!isCurrent()) return false;
      final saved = (await transaction.get(progress)).data();
      final active = (await transaction.get(policyRef)).data();
      if (!isCurrent() ||
          active?['revision'] != current['revision'] ||
          saved?['revision'] != current['revision'] ||
          saved?['phase'] != current['phase'] ||
          saved?['cursor'] != current['cursor']) {
        return false;
      }
      for (final reference in page) {
        final data = reference.data();
        final conversationId = group
            ? 'family'
            : data['conversationId'] as String;
        final message = family
            .collection('chat')
            .doc(conversationId)
            .collection('messages')
            .doc(reference.id);
        final deadline = deadlineFor(data);
        if (deleting || (deadline != null && deadline <= now)) {
          transaction.delete(message);
          transaction.delete(reference.reference);
        } else {
          final ttl = deadline == null
              ? null
              : Timestamp.fromMillisecondsSinceEpoch(deadline);
          if (data['retentionDeleteAfter'] != ttl) {
            transaction.update(message, {'retentionDeleteAfter': ttl});
            transaction.update(reference.reference, {
              'retentionDeleteAfter': ttl,
            });
          }
        }
      }
      transaction.set(progress, next);
      return true;
    });
    bool committed;
    try {
      committed = await commitPage();
    } on FirebaseException catch (error) {
      // Firestore may expire a canonical message before its reference.
      // Rules permit removing a reference independently only in that case.
      if (error.code != 'not-found' && error.code != 'permission-denied') {
        rethrow;
      }
      var removedOrphan = false;
      for (final reference in page) {
        if (!isCurrent()) return;
        try {
          await reference.reference.delete();
          removedOrphan = true;
        } on FirebaseException catch (deleteError) {
          if (deleteError.code != 'permission-denied') rethrow;
        }
      }
      if (!removedOrphan) {
        if (deleting || error.code != 'permission-denied' || !isCurrent()) {
          rethrow;
        }
        final refreshedAt = await readServerTime();
        if (refreshedAt == null ||
            !page.any((reference) {
              final deadline = deadlineFor(reference.data());
              return deadline != null &&
                  deadline > now &&
                  deadline <= refreshedAt;
            })) {
          rethrow;
        }
        now = refreshedAt;
      }
      continue;
    }
    if (!committed) return;
    job = next;
  }
}
