import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_lifecycle_state_provider.dart';
import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family/family_providers.dart';
import '../../../common/family/firestore_family_status_reader.dart';
import '../../../common/platform/network_connection_provider.dart';
import 'family_chat_database_provider.dart';

final privateChatCleanupProvider = StreamProvider.autoDispose<void>((
  ref,
) async* {
  if (ref.watch(appLifecycleProvider) != AppLifecycleState.resumed) {
    return;
  }
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final mode = ref.watch(applicationDeviceModeProvider).asData?.value;
  final firestore = ref.watch(familyChatDatabaseProvider);
  final connections = ref.watch(networkConnectionProvider).asData?.value;
  if (uid == null ||
      firestore == null ||
      mode != ApplicationDeviceMode.patient ||
      connections == null ||
      connections.every(
        (connection) => connection == ConnectivityResult.none,
      )) {
    return;
  }
  ref.watch(secureFamilyStatusProvider(uid));
  String? currentUid() =>
      FirebaseAuth.instanceFor(app: firestore.app).currentUser?.uid;
  final statusReader = FirestoreFamilyStatusReader(firestore, currentUid);
  const fromServer = GetOptions(source: Source.server);
  StreamIterator<QuerySnapshot<Map<String, dynamic>>>? activeJobs;
  ref.onDispose(() => unawaited(activeJobs?.cancel()));
  bool isCurrent() => ref.mounted && currentUid() == uid;
  while (isCurrent()) {
    try {
      final status = await statusReader.read(expectedUid: uid);
      final familyId = status['familyId'];
      if (familyId is! String || !isCurrent()) return;
      final family = firestore.collection('families').doc(familyId);
      final iterator = StreamIterator(
        family
            .collection('privateChatCleanup')
            .limit(30)
            .snapshots(includeMetadataChanges: true),
      );
      activeJobs = iterator;
      await _drainJobs(firestore, family, iterator, fromServer, isCurrent);
      return;
    } on FirebaseException catch (error) {
      if (!isCurrent()) return;
      debugPrint('Private chat cleanup will retry: ${error.code}');
    } finally {
      final iterator = activeJobs;
      activeJobs = null;
      await iterator?.cancel();
    }
    await Future<void>.delayed(const Duration(seconds: 10));
  }
});

Future<void> _drainJobs(
  FirebaseFirestore firestore,
  DocumentReference<Map<String, dynamic>> family,
  StreamIterator<QuerySnapshot<Map<String, dynamic>>> jobs,
  GetOptions fromServer,
  bool Function() isCurrent,
) async {
  while (isCurrent() && await jobs.moveNext()) {
    if (!isCurrent()) return;
    final snapshot = jobs.current;
    if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
      continue;
    }
    for (final job in snapshot.docs) {
      final references = family
          .collection('privateChatMessageRefs')
          .where('audience', arrayContains: job.id)
          .limit(40);
      while (isCurrent()) {
        final page = await references.get(fromServer);
        if (!isCurrent()) return;
        if (page.docs.isEmpty) {
          final inbox = family.collection('chatInboxes').doc(job.id);
          final indexes = await inbox
              .collection('chatMessageIndex')
              .limit(40)
              .get(fromServer);
          if (!isCurrent()) return;
          if (indexes.docs.isNotEmpty) {
            final batch = firestore.batch();
            for (final index in indexes.docs) {
              batch.delete(index.reference);
              batch.delete(inbox.collection('messageBodies').doc(index.id));
            }
            await batch.commit();
            continue;
          }
          final threads = await inbox
              .collection('threads')
              .limit(30)
              .get(fromServer);
          if (!isCurrent()) return;
          if (threads.docs.isNotEmpty) {
            final batch = firestore.batch();
            for (final thread in threads.docs) {
              batch.delete(thread.reference);
            }
            await batch.commit();
            continue;
          }
          await job.reference.delete();
          break;
        }
        for (final reference in page.docs) {
          if (!isCurrent()) return;
          final conversation = job.data()['conversationId'] as String;
          if (reference.data()['conversationId'] != conversation) {
            throw StateError('Private chat cleanup reference changed');
          }
          final batch = firestore.batch();
          batch.delete(
            family.collection('chat/$conversation/messages').doc(reference.id),
          );
          for (final owner
              in (reference.data()['audience'] as List).cast<String>()) {
            final inbox = family.collection('chatInboxes').doc(owner);
            batch.delete(
              inbox.collection('chatMessageIndex').doc(reference.id),
            );
            batch.delete(inbox.collection('messageBodies').doc(reference.id));
          }
          for (final uid
              in (reference.data()['participants'] as Map).keys
                  .cast<String>()) {
            batch.delete(
              family
                  .collection('chatRetentionQueue/$uid/pending')
                  .doc(reference.id),
            );
          }
          batch.delete(reference.reference);
          await batch.commit();
        }
      }
    }
  }
}
