import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import '../../../core/data_sources/firestore/family_membership_path.dart';
import '../../../common/backend/authenticated_callable_transport.dart';
import '../domain/family_chat_conversation_id.dart';
import '../domain/family_chat_retention_cycle.dart';
import '../domain/family_chat_settings_access.dart';
import 'firestore_family_chat_retention.dart';
import 'firestore_family_chat_writer.dart';

class FirestoreFamilyChatReads implements FamilyChatSettingsAccess {
  final _runningRetention = <(String, String)>{};
  final _changedRetention = <(String, String)>{};
  final _resumingInitialRetention = <(String, String)>{};
  FirestoreFamilyChatReads(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  static Map<String, String> conversations(
    String uid,
    Map<String, dynamic> config,
  ) {
    final members = (config['members'] as List).cast<Map>();
    final child = members.firstWhere((member) => member['role'] == 'child');
    final childUid = child['uid'] as String;
    return {
      'family': 'family',
      for (final member in members)
        if (member['uid'] != uid && (uid == childUid || member == child))
          member['uid'] as String: familyChatConversationId(
            uid,
            member['uid'] as String,
            childUid,
          ),
    };
  }

  Stream<List<Map<String, dynamic>>> watchDirectMessages({
    required String uid,
    required Map<String, dynamic> config,
    required int serverNow,
  }) async* {
    final floor = await _directFloor(uid, config, serverNow);
    if (currentUid() != uid) return;
    final subscriptions =
        <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];
    final updates = StreamController<List<Map<String, dynamic>>>(
      onCancel: () async {
        await Future.wait(subscriptions.map((entry) => entry.cancel()));
      },
    );
    for (final id in conversations(uid, config).values) {
      subscriptions.add(
        _directQuery(
          uid,
          config,
          id,
          floor,
        ).limit(50).snapshots(includeMetadataChanges: true).listen((result) {
          if (currentUid() != uid || result.metadata.isFromCache) return;
          updates.add([
            for (final row in result.docs)
              if (!row.metadata.hasPendingWrites &&
                  matchesCurrentFamilyChatPeer(row.data(), config, uid))
                _directMessage(row.id, row.data(), config),
          ]);
        }, onError: updates.addError),
      );
    }
    yield* updates.stream;
  }

  static bool matchesCurrentFamilyChatPeer(
    Map<String, dynamic> message,
    Map<String, dynamic> config,
    String uid,
  ) {
    if (message['conversationId'] == 'family') return true;
    final participants = message['participants'];
    if (participants is! Map ||
        participants.length != 2 ||
        participants[uid] != config['epoch']) {
      return false;
    }
    return (config['members'] as List).cast<Map>().any((member) {
      final peer = member['uid'];
      return peer != uid &&
          participants[peer] != null &&
          participants[peer] == member['epoch'];
    });
  }

  Future<Timestamp> _directFloor(
    String uid,
    Map<String, dynamic> config,
    int serverNow,
  ) async {
    if (currentUid() != uid) throw const CallableFailure('unauthenticated');
    final familyId = config['familyId'] as String;
    final epoch = config['epoch'] as String;
    final policy = config['policy'] as Map;
    final account =
        (await firestore
                .collection('familyChatAccounts')
                .doc(uid)
                .get(const GetOptions(source: Source.server)))
            .data();
    if (currentUid() != uid) throw const CallableFailure('unauthenticated');
    final cutoff = familyChatRetiredBefore(policy, serverNow + 5000);
    final width = familyChatCycleWidth(policy);
    final legacyCutoff = policy['cycleStartedAt'] == null && width != null
        ? serverNow + 5000 - width
        : 0;
    var floor = Timestamp.fromMillisecondsSinceEpoch(
      cutoff > legacyCutoff ? cutoff : legacyCutoff,
    );
    if (account?['historyFamilyId'] == familyId &&
        account?['historyEpoch'] == epoch) {
      final cleared = account?['historyClearedAt'];
      if (cleared is Timestamp && cleared.compareTo(floor) > 0) floor = cleared;
    }
    return floor;
  }

  Query<Map<String, dynamic>> _directQuery(
    String uid,
    Map<String, dynamic> config,
    String conversation,
    Timestamp floor, {
    bool descending = true,
    bool unread = false,
  }) {
    final epoch = config['epoch'] as String;
    final familyId = config['familyId'] as String;
    final owner = sha256.convert(utf8.encode('$uid:$epoch')).toString();
    var query = firestore
        .collection('families/$familyId/chat/$conversation/messages')
        .where(unread ? 'unreadAudience' : 'audience', arrayContains: owner)
        .where('createdAt', isGreaterThanOrEqualTo: floor);
    if (conversation != 'family') {
      final caregiver = (config['members'] as List).cast<Map>().firstWhere(
        (member) => member['uid'] == conversation,
      );
      query = query.where('caregiverEpoch', isEqualTo: caregiver['epoch']);
    }
    return query
        .orderBy('createdAt', descending: descending)
        .orderBy(FieldPath.documentId, descending: descending);
  }

  Map<String, dynamic> _directMessage(
    String id,
    Map<String, dynamic> data,
    Map<String, dynamic> config,
  ) {
    final created = data['createdAt'] as Timestamp;
    final sentAt = created.millisecondsSinceEpoch;
    final policy = config['policy'] as Map;
    final receipts = (data['receipts'] as Map).cast<String, Map>();
    int? millis(Object? value) =>
        value is Timestamp ? value.millisecondsSinceEpoch : value as int?;
    final members = (config['members'] as List).cast<Map>();
    final membersByUid = {for (final member in members) member['uid']: member};
    final participants = (data['participants'] as Map).keys;
    return {
      for (final entry in data.entries)
        if (entry.key != 'retentionDeleteAfter') entry.key: entry.value,
      'kind': data['kind'] ?? 'text',
      'id': id,
      'createdAt': sentAt,
      '_directFirestore': true,
      'sentAt': sentAt,
      'sequence': created.seconds * 1000000 + created.nanoseconds ~/ 1000,
      'historyGeneration': config['historyGeneration'] ?? 0,
      'policyRevision': policy['revision'] ?? 0,
      'expiresAt': familyChatMessageDeadline(policy, sentAt),
      'names': {
        for (final participant in participants)
          participant:
              (participant == data['senderUid']
                  ? data['senderDisplayName']
                  : null) ??
              membersByUid[participant]?['displayName'] ??
              '',
      },
      'roles': {
        for (final participant in participants)
          participant: membersByUid[participant]?['role'] ?? '',
      },
      'receipts': {
        for (final entry in receipts.entries)
          entry.key: {
            'deliveredAt': millis(entry.value['deliveredAt']),
            'readAt': millis(entry.value['readAt']),
          },
      },
    };
  }

  Stream<String?> watchInbox({
    required String uid,
    required String familyId,
    required String epoch,
  }) {
    final owner = sha256.convert(utf8.encode('$uid:$epoch')).toString();
    final family = firestore.collection('families').doc(familyId);
    Stream<Map<String, dynamic>?> watch(
      DocumentReference<Map<String, dynamic>> doc,
    ) => doc
        .snapshots(includeMetadataChanges: true)
        .where(
          (snapshot) => !snapshot.metadata.isFromCache && currentUid() == uid,
        )
        .map((snapshot) => snapshot.data());
    return Stream<String?>.multi((controller) {
      final inbox = watch(family.collection('chatInboxes').doc(owner))
          .map(
            (data) => '${data?['messageVersion']}:${data?['receiptVersion']}',
          )
          .distinct()
          .listen(controller.add, onError: controller.addError);
      final policy = watch(family.collection('chatConfig').doc('current'))
          .map((data) => 'policy:${data?['revision']}')
          .distinct()
          .listen(controller.add, onError: controller.addError);
      controller.onCancel = () async {
        await Future.wait([inbox.cancel(), policy.cancel()]);
      };
    });
  }

  Stream<String> watchRoster({required String uid, required String familyId}) =>
      firestore
          .doc('families/$familyId')
          .snapshots(includeMetadataChanges: true)
          .where(
            (snapshot) => !snapshot.metadata.isFromCache && currentUid() == uid,
          )
          .map((snapshot) => '${snapshot.data()?['memberUids']}')
          .distinct();

  Future<void> _assertAllowed(
    String uid,
    Future<bool> Function() allowRequest,
  ) async {
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    if (currentUid() != uid) throw const CallableFailure('unauthenticated');
  }

  Future<Map<String, dynamic>> fetchMessageStates({
    required String uid,
    required String familyId,
    required List<String> ids,
    required Map policy,
    required String conversationId,
    Map<String, dynamic>? config,
    required Future<bool> Function() allowRequest,
  }) async {
    await _assertAllowed(uid, allowRequest);
    final collection = firestore.collection(
      'families/$familyId/chat/$conversationId/messages',
    );
    try {
      final messages = await Future.wait([
        for (final id in ids)
          () async {
            final DocumentSnapshot<Map<String, dynamic>> snapshot;
            try {
              snapshot = await collection
                  .doc(id)
                  .get(const GetOptions(source: Source.server));
            } on FirebaseException catch (error) {
              // Rules also deny expired history and messages from a previous
              // membership generation, matching the old states visibility.
              if (error.code == 'permission-denied') return null;
              rethrow;
            }
            if (snapshot.metadata.hasPendingWrites) return null;
            final data = snapshot.data();
            if (data == null || data['conversationId'] != conversationId) {
              return null;
            }
            if (data['createdAt'] is Timestamp) {
              return _directMessage(
                snapshot.id,
                data,
                config ?? {'policy': policy, 'members': const []},
              );
            }
            final generation =
                (data.remove('historyGenerations') as Map?)?[uid];
            data.remove('clientBodyVersion');
            data.remove('digest');
            final receipts = (data['receipts'] as Map).cast<String, Map>();
            int? milliseconds(Object? value) => value is Timestamp
                ? value.millisecondsSinceEpoch
                : value as int?;
            final sent = data['sentAt'] as int;
            var expiry = data['expiresAt'] as int?;
            final deadline = familyChatCycleDeadline(policy, sent);
            if (deadline != null && (expiry == null || deadline < expiry)) {
              expiry = deadline;
            }
            for (final change in policy['shortenings'] as List? ?? []) {
              if ((change['revision'] as int) <=
                  (data['policyRevision'] as int)) {
                continue;
              }
              final limit = sent + (change['days'] as int) * 86400000;
              if (expiry == null || limit < expiry) expiry = limit;
            }
            return {
              ...data,
              'id': snapshot.id,
              'historyGeneration': generation ?? 0,
              'expiresAt': expiry,
              'receipts': {
                for (final receipt in receipts.entries)
                  receipt.key: {
                    'deliveredAt': milliseconds(receipt.value['deliveredAt']),
                    'readAt': milliseconds(receipt.value['readAt']),
                  },
              },
            };
          }(),
      ]);
      await _assertAllowed(uid, allowRequest);
      return {'messages': messages.nonNulls.toList()};
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  Future<Map<String, dynamic>> fetchPage({
    required String uid,
    required Map<String, dynamic> config,
    required Map<String, Object?> request,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    await _assertAllowed(uid, allowRequest);
    final target = request['targetUid'] as String;
    final conversation = conversations(uid, config)[target];
    if (conversation == null) throw const CallableFailure('permission-denied');
    final after = request['after'] as int?;
    final before = request['before'] as int?;
    final afterId = request['afterId'] as String?;
    final boundaryId = after != null ? afterId : request['beforeId'] as String?;
    final floor = await _directFloor(uid, config, serverNow);
    var query = _directQuery(
      uid,
      config,
      conversation,
      floor,
      descending: after == null,
    );
    if (after != null || before != null) {
      final boundary = [
        Timestamp.fromDate(
          DateTime.fromMicrosecondsSinceEpoch(after ?? before!, isUtc: true),
        ),
        if (boundaryId != null) boundaryId,
      ];
      query = after != null && afterId == null
          ? query.startAt(boundary)
          : query.startAfter(boundary);
    }
    try {
      final rows =
          (await query.limit(50).get(const GetOptions(source: Source.server)))
              .docs;
      await _assertAllowed(uid, allowRequest);
      final messages = [
        for (final row in rows)
          if (!row.metadata.hasPendingWrites &&
              matchesCurrentFamilyChatPeer(row.data(), config, uid))
            _directMessage(row.id, row.data(), config),
      ];
      final scanned = rows.where(
        (row) =>
            !row.metadata.hasPendingWrites &&
            row.data()['createdAt'] is Timestamp,
      );
      final oldest = after == null ? scanned.lastOrNull : scanned.firstOrNull;
      final newest = after == null ? scanned.firstOrNull : scanned.lastOrNull;
      int? sequence(QueryDocumentSnapshot<Map<String, dynamic>>? row) {
        final created = row?.data()['createdAt'] as Timestamp?;
        return created == null
            ? null
            : created.seconds * 1000000 + created.nanoseconds ~/ 1000;
      }

      return {
        'messages': after == null ? messages.reversed.toList() : messages,
        'cursor': sequence(newest) ?? after ?? 0,
        'cursorId': newest?.id ?? afterId,
        'oldestCursor': sequence(oldest),
        'oldestCursorId': oldest?.id,
        'hasMore': rows.length == 50,
        'serverTime': serverNow,
        'policy': config['policy'],
      };
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  Future<Map<String, dynamic>> fetchConversations({
    required String uid,
    required Map<String, dynamic> config,
    required String after,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    await _assertAllowed(uid, allowRequest);
    final floor = await _directFloor(uid, config, serverNow);
    final names = {
      for (final member in (config['members'] as List).cast<Map>())
        member['uid']: member['displayName'],
    };
    final entries =
        conversations(
            uid,
            config,
          ).entries.where((entry) => entry.value.compareTo(after) > 0).toList()
          ..sort((a, b) => a.value.compareTo(b.value));
    try {
      final rows = await Future.wait([
        for (final entry in entries)
          () async {
            final unread = await _directQuery(
              uid,
              config,
              entry.value,
              floor,
              unread: true,
            ).limit(1).get(const GetOptions(source: Source.server));
            return {
              'id': entry.value,
              'targetUid': entry.key,
              'displayName': names[entry.key],
              'active': true,
              'hasUnread': unread.docs.isNotEmpty,
            };
          }(),
      ]);
      await _assertAllowed(uid, allowRequest);
      return {
        'conversations': rows,
        'cursor': entries.lastOrNull?.value ?? after,
        'hasMore': false,
        'historyGeneration': config['historyGeneration'] ?? 0,
        'familyId': config['familyId'],
        'epoch': config['epoch'],
        'serverTime': serverNow,
      };
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  @override
  Future<Map<String, dynamic>> fetchSettings(String uid) async {
    final settings = await _fetchConfiguration(uid, includeChat: false);
    if (settings['familyId'] case final String familyId) {
      if (settings['canManage'] == true) _resumeRetention(uid, familyId);
      final key = (uid, familyId);
      if (_resumingInitialRetention.add(key)) {
        unawaited(
          FirestoreFamilyChatWriter(firestore)
              .resumeRetention(
                uid,
                familyId,
                isCurrent: () => currentUid() == uid,
              )
              .whenComplete(() => _resumingInitialRetention.remove(key)),
        );
      }
    }
    return settings;
  }

  void _resumeRetention(String uid, String familyId, {bool changed = false}) {
    final key = (uid, familyId);
    if (!_runningRetention.add(key)) {
      if (changed) _changedRetention.add(key);
      return;
    }
    unawaited(() async {
      try {
        await resumeFirestoreChatRetention(
          firestore: firestore,
          familyId: familyId,
          uid: uid,
          isCurrent: () => currentUid() == uid,
        );
      } catch (error, stack) {
        developer.log(
          'Chat retention will resume from the saved cursor',
          name: 'family_chat',
          error: error is FirebaseException ? error.code : error.runtimeType,
          stackTrace: stack,
        );
      } finally {
        _runningRetention.remove(key);
        if (_changedRetention.remove(key) && currentUid() == uid) {
          _resumeRetention(uid, familyId);
        }
      }
    }());
  }

  Future<Map<String, dynamic>> fetchConfiguration(String uid) =>
      _fetchConfiguration(uid, includeChat: true);

  Future<Map<String, dynamic>> _fetchConfiguration(
    String uid, {
    required bool includeChat,
  }) async {
    bool signedIn() => currentUid() == uid;
    if (!signedIn()) throw const CallableFailure('unauthenticated');
    try {
      final clock = firestore.doc('familyChatServerTime/$uid');
      if (includeChat) {
        await clock
            .set({'at': FieldValue.serverTimestamp()})
            .timeout(const Duration(seconds: 8));
        if (!signedIn()) throw const CallableFailure('unauthenticated');
      }
      final result = await firestore.runTransaction((transaction) async {
        final binding = (await transaction.get(
          firestore.doc(familyMembershipPath(uid)),
        )).data();
        final familyId = binding?['familyId'];
        if (familyId is! String || familyId.isEmpty) {
          throw const CallableFailure(
            'permission-denied',
            rejectionCode: 'permission-denied',
          );
        }
        final family = firestore.doc('families/$familyId');
        final roster = (await transaction.get(family)).data();
        final member = (await transaction.get(
          family.collection('members').doc(uid),
        )).data();
        final managers = roster?['managerUids'];
        final role = member?['role'];
        if (managers is! List ||
            (role != 'child' && role != 'managingCaregiver') ||
            binding?['role'] != role) {
          throw const CallableFailure(
            'permission-denied',
            rejectionCode: 'permission-denied',
          );
        }
        final epoch = sha256
            .convert(
              utf8.encode(
                jsonEncode([
                  member?['invitationId'] ?? '',
                  member?['joinedAt'] ?? 0,
                ]),
              ),
            )
            .toString();
        final preferences = (await transaction.get(
          firestore.doc('familyChatAccounts/$uid'),
        )).data();
        final policy = (await transaction.get(
          family.collection('chatConfig').doc('current'),
        )).data();
        final members = <Map<String, dynamic>>[];
        int? serverTime;
        if (includeChat) {
          final timestamp = (await transaction.get(clock)).data()?['at'];
          if (timestamp is! Timestamp) {
            throw const CallableFailure('unavailable');
          }
          serverTime = timestamp.millisecondsSinceEpoch;
          for (final memberUid
              in (roster!['memberUids'] as List).cast<String>()) {
            final profile = (await transaction.get(
              family.collection('chatProfiles').doc(memberUid),
            )).data();
            if (profile == null) throw const CallableFailure('unavailable');
            members.add({...profile, 'uid': memberUid});
          }
        }
        return <String, dynamic>{
          'uid': uid,
          'familyId': familyId,
          'epoch': epoch,
          'role': role,
          if (includeChat) 'members': members,
          if (serverTime != null) 'serverTime': serverTime,
          'historyGeneration':
              preferences?['historyFamilyId'] == familyId &&
                  preferences?['historyEpoch'] == epoch
              ? (preferences?['historyGeneration'] ?? 0)
              : 0,
          'canManage': managers.isEmpty
              ? (roster?['childUid'] == uid)
              : managers.first == uid,
          'policyConfigured': policy != null,
          'account': {
            'enabled': preferences?['enabled'] ?? true,
            'revision': preferences?['revision'] ?? 0,
            'offGeneration': preferences?['offGeneration'] ?? 0,
          },
          'policy': {
            if (includeChat && policy != null) ...policy,
            if (policy?['cycleStartedAt'] case final Timestamp start)
              'cycleStartedAt': start.millisecondsSinceEpoch,
            'enabled': policy?['enabled'] ?? true,
            'revision': policy?['revision'] ?? 0,
            'offGeneration': policy?['offGeneration'] ?? 0,
            'retention': policy?['retention'] ?? 'week',
          },
        };
      });
      if (!signedIn()) throw const CallableFailure('unauthenticated');
      return result;
    } on TimeoutException {
      throw const CallableFailure('unavailable');
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  @override
  Future<void> setAccountEnabled({
    required String uid,
    required bool enabled,
    required int expectedRevision,
    required Future<bool> Function() allowRequest,
  }) async {
    final account = firestore.collection('familyChatAccounts').doc(uid);
    try {
      await firestore.runTransaction((transaction) async {
        await _assertAllowed(uid, allowRequest);
        final previous = (await transaction.get(account)).data();
        final binding = (await transaction.get(
          firestore.doc(familyMembershipPath(uid)),
        )).data();
        final familyId = binding?['familyId'];
        if (familyId is! String) {
          throw const CallableFailure('permission-denied');
        }
        final family = firestore.doc('families/$familyId');
        final member = (await transaction.get(
          family.collection('members').doc(uid),
        )).data();
        if (member == null) throw const CallableFailure('permission-denied');
        if ((previous?['revision'] ?? 0) != expectedRevision) {
          throw const CallableFailure(
            'already-exists',
            rejectionCode: 'already-exists',
          );
        }
        final offGeneration = previous?['offGeneration'] as int? ?? 0;
        await _assertAllowed(uid, allowRequest);
        transaction.set(family.collection('chatProfiles').doc(uid), {
          'displayName': member['displayName'] ?? '',
          'photoUrl': member['photoUrl'],
          'role': member['role'],
          'epoch': sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    member['invitationId'] ?? '',
                    member['joinedAt'] ?? 0,
                  ]),
                ),
              )
              .toString(),
          'enabled': enabled,
        });
        transaction.set(account, {
          'enabled': enabled,
          'revision': expectedRevision + 1,
          'offGeneration':
              offGeneration +
              ((previous?['enabled'] != false && !enabled) ? 1 : 0),
        }, SetOptions(merge: true));
      });
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  @override
  Future<void> setFamilyRetention({
    required String uid,
    required String familyId,
    required String retention,
    required int expectedRevision,
    required bool initializeOnly,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    final policy = firestore.doc('families/$familyId/chatConfig/current');
    try {
      await firestore.runTransaction((transaction) async {
        await _assertAllowed(uid, allowRequest);
        final previous = (await transaction.get(policy)).data();
        if (initializeOnly && previous != null) return;
        if ((previous?['revision'] ?? 0) != expectedRevision) {
          throw const CallableFailure(
            'already-exists',
            rejectionCode: 'already-exists',
          );
        }
        final cutoff = familyChatRetiredBefore({
          ...?previous,
          'cycleStartedAt': (previous?['cycleStartedAt'] as Timestamp?)
              ?.millisecondsSinceEpoch,
        }, serverNow);
        await _assertAllowed(uid, allowRequest);
        transaction.set(policy, {
          'enabled': previous?['enabled'] ?? true,
          'offGeneration': previous?['offGeneration'] ?? 0,
          'shortenings': previous?['shortenings'] ?? const [],
          'revision': expectedRevision + 1,
          'retention': retention,
          'cycleStartedAt': FieldValue.serverTimestamp(),
          'retiredBefore': cutoff,
        }, SetOptions(merge: true));
        if (!initializeOnly) {
          transaction.set(
            firestore.doc('families/$familyId/chatRetentionProgress/current'),
            {
              'revision': expectedRevision + 1,
              'phase': 'deleteFamily',
              'cursor': null,
              'cursorCreatedAt': null,
            },
          );
        }
      });
      if (!initializeOnly) _resumeRetention(uid, familyId, changed: true);
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async {
    final owner = sha256.convert(utf8.encode('$uid:$epoch')).toString();
    final family = firestore.collection('families').doc(familyId);
    final library = family
        .collection('chatShortcuts')
        .doc(canShareQuestions ? 'questions' : owner);
    final order = family.collection('chatShortcutOrders').doc(owner);
    await _assertAllowed(uid, allowRequest);
    try {
      final result = await firestore.runTransaction((transaction) async {
        await _assertAllowed(uid, allowRequest);
        final orderData = (await transaction.get(order)).data();
        await _assertAllowed(uid, allowRequest);
        final libraryData = (await transaction.get(library)).data();
        return {
          'items': libraryData?['items'],
          'revision': libraryData?['revision'] ?? 0,
          'order': orderData?['ids'] ?? <String>[],
          'orderRevision': orderData?['revision'] ?? 0,
        };
      });
      await _assertAllowed(uid, allowRequest);
      return result;
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }

  Future<Map<String, dynamic>> writeShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required bool orderOnly,
    required int expectedRevision,
    required List values,
    required Future<bool> Function() allowRequest,
  }) async {
    final owner = sha256.convert(utf8.encode('$uid:$epoch')).toString();
    final family = firestore.collection('families').doc(familyId);
    final ref = orderOnly
        ? family.collection('chatShortcutOrders').doc(owner)
        : family
              .collection('chatShortcuts')
              .doc(canShareQuestions ? 'questions' : owner);
    await _assertAllowed(uid, allowRequest);
    try {
      await firestore.runTransaction((transaction) async {
        await _assertAllowed(uid, allowRequest);
        final previous = (await transaction.get(ref)).data();
        if ((previous?['revision'] ?? 0) != expectedRevision) {
          throw const CallableFailure(
            'already-exists',
            rejectionCode: 'already-exists',
          );
        }
        await _assertAllowed(uid, allowRequest);
        transaction.set(ref, {
          if (orderOnly) 'ids': values else 'items': values,
          'revision': expectedRevision + 1,
        });
      });
      return {'ok': true};
    } on FirebaseException catch (error) {
      throw CallableFailure(error.code);
    }
  }
}
