import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/notifications/firebase_background_handler.dart';
import 'package:diabeatthis/core/notifications/domain/events/family_chat_notification.dart';
import 'package:diabeatthis/core/notifications/inbox/notification_inbox_entry.dart';
import 'package:diabeatthis/core/notifications/inbox/notification_inbox_store.dart';
import 'package:diabeatthis/core/notifications/mappers/android_notification_details_mapper.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/application/family_chat_background.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_guard_fence.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_notification_platform.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_receipts.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_writer.dart';
import 'package:diabeatthis/features/family_chat/notifications/family_chat_presenter.dart';
import 'package:diabeatthis/features/family_chat/notifications/family_chat_registration.dart';
import 'package:diabeatthis/features/family_chat/notifications/family_chat_retry_guard.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/domain/family_request_database.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:drift/native.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/legacy_family_chat_test_transport.dart';

class _PushReads extends Fake implements FirestoreFamilyChatReads {
  _PushReads(this.message);
  final Map<String, dynamic> message;
  final requestedConversations = <String>[];
  List<Map<String, dynamic>> historyMessages = [];
  bool enabled = true;
  void Function()? afterRead;
  int firestoreAccessCount = 0;
  int messageStateReadCount = 0;

  @override
  FirebaseFirestore get firestore {
    firestoreAccessCount++;
    throw const CallableFailure('unavailable');
  }

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async => {
    'uid': uid,
    'familyId': 'f',
    'epoch': 'epoch',
    'serverTime': 1000,
    'account': {'enabled': enabled, 'offGeneration': 0},
    'policy': {'enabled': true, 'offGeneration': 0, 'retention': 'week'},
    'members': [
      {
        'uid': 'child',
        'role': 'child',
        'displayName': 'Dziecko',
        'epoch': 'epoch',
      },
      {
        'uid': 'mom',
        'role': 'managingCaregiver',
        'displayName': 'Mama',
        'epoch': 'm',
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> fetchMessageStates({
    required String uid,
    required String familyId,
    required List<String> ids,
    required Map policy,
    required String conversationId,
    Map<String, dynamic>? config,
    required Future<bool> Function() allowRequest,
  }) async {
    expect(await allowRequest(), isTrue);
    messageStateReadCount++;
    requestedConversations.add(conversationId);
    afterRead?.call();
    return {
      'messages': [Map<String, dynamic>.of(message)],
      'serverTime': 1000,
    };
  }

  @override
  Future<Map<String, dynamic>> fetchPage({
    required String uid,
    required Map<String, dynamic> config,
    required Map<String, Object?> request,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    expect(await allowRequest(), isTrue);
    final target = request['targetUid'];
    final messages = historyMessages
        .where(
          (row) => target == 'family'
              ? row['conversationId'] == 'family'
              : row['conversationId'] != 'family',
        )
        .toList();
    final oldest = messages.isEmpty ? null : messages.last;
    final newest = messages.isEmpty ? null : messages.first;
    return {
      'messages': messages,
      'cursor': newest?['sequence'] ?? 0,
      'cursorId': newest?['id'],
      'oldestCursor': oldest?['sequence'] ?? 9007199254740991,
      'hasMore': false,
      'serverTime': serverNow,
      'historyGeneration': config['historyGeneration'] ?? 0,
      'policy': config['policy'],
    };
  }

  @override
  Future<Map<String, dynamic>> fetchConversations({
    required String uid,
    required Map<String, dynamic> config,
    required String after,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    expect(await allowRequest(), isTrue);
    final rows = [
      {
        'id': 'direct_opaque',
        'targetUid': 'mom',
        'displayName': 'Mama',
        'active': true,
        'hasUnread': true,
      },
      {
        'id': 'family',
        'targetUid': 'family',
        'displayName': 'Rodzina',
        'active': true,
        'hasUnread': true,
      },
    ].where((row) => (row['id'] as String).compareTo(after) > 0).toList();
    return {
      'conversations': rows,
      'cursor': rows.lastOrNull?['id'] ?? after,
      'hasMore': false,
      'historyGeneration': config['historyGeneration'] ?? 0,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'serverTime': serverNow,
    };
  }

  @override
  Stream<List<Map<String, dynamic>>> watchDirectMessages({
    required String uid,
    required Map<String, dynamic> config,
    required int serverNow,
  }) => Stream.empty();

  @override
  Stream<String> watchRoster({required String uid, required String familyId}) =>
      Stream.empty();

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async => {
    'items': <Map<String, dynamic>>[],
    'revision': 0,
    'orderRevision': 0,
  };
}

class _PushReceipts extends Fake implements FirestoreFamilyChatReceipts {
  final acknowledged = <List<Map<String, Object?>>>[];
  Future<void> Function()? beforeAcknowledge;
  bool failReadAck = false;
  int acknowledgeCallCount = 0;

  @override
  Future<Map<String, dynamic>> acknowledge({
    required String uid,
    required String familyId,
    required String epoch,
    required List<Map<String, Object?>> items,
    required Future<bool> Function() allowRequest,
  }) async {
    acknowledgeCallCount++;
    expect(await allowRequest(), isTrue);
    await beforeAcknowledge?.call();
    if (failReadAck && items.any((item) => item['read'] == true)) {
      throw const CallableFailure('unavailable');
    }
    acknowledged.add(items);
    return {
      'acknowledged': ['question'],
      'ignored': [],
    };
  }
}

class _PushWriter extends Fake implements FirestoreFamilyChatWriter {
  final sent = <Map<String, Object?>>[];
  Completer<void>? sendEntered, sendCompletion;
  Object? failure;

  @override
  String allocateId(String familyId) => 'reply_$familyId';

  @override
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
    sent.add({
      'uid': uid,
      'familyId': familyId,
      'messageId': messageId,
      'targetUid': targetUid,
      'childUid': childUid,
      'senderDisplayName': senderDisplayName,
      'eligibleParticipants': eligibleParticipants,
      'accountOffGeneration': accountOffGeneration,
      'familyOffGeneration': familyOffGeneration,
      'text': text,
      'kind': kind,
      'answers': answers,
      'replyTo': replyTo,
      'answerIndex': answerIndex,
      'requestId': requestId,
    });
    sendEntered?.complete();
    await sendCompletion?.future;
    if (failure != null) throw failure!;
  }
}

class _PushFamilyRequestDatabase extends Fake implements FamilyRequestDatabase {
  _PushFamilyRequestDatabase(this.request);
  final FamilyRequest request;
  final addresses = <FamilyRequestAddress>[];

  @override
  Future<FamilyRequest?> read(FamilyRequestAddress address) async {
    addresses.add(address);
    return request;
  }
}

class _Api implements FamilyChatApi {
  bool enabled = true, failSend = false;
  bool failReadAck = false;
  bool offline = false;
  Map<String, dynamic>? notificationConfig;
  Future<void> Function()? onConfig;
  Future<void> Function()? onSend;
  int ticket = 0, sendCount = 0;
  Completer<void>? statesGate;
  CallableFailure? sendRejection;
  final requests = <(String, Map<String, Object?>)>[];
  final message = <String, dynamic>{
    'id': 'question',
    'senderUid': 'mom',
    'conversationId': 'direct_opaque',
    'participants': {'child': 'epoch', 'mom': 'm'},
    'names': {'mom': 'Mama'},
    'kind': 'question',
    'text': 'Masz śniadanie?',
    'answers': ['Mam'],
    'sequence': 1,
    'sentAt': 900,
    'expiresAt': 10000,
    'receipts': {
      'child': <String, dynamic>{'deliveredAt': null, 'readAt': null},
    },
  };
  final sent = <String, Map<String, dynamic>>{};

  /// Simulates the transport's identity resolution for one operation.
  String? identityHeldOperation;
  Completer<void>? identityEntered, identityRelease;
  final rejected = <String>[];
  @override
  Future<Map<String, dynamic>> call(
    String operation,
    Map<String, Object?> data, {
    Future<bool> Function()? allowRequest,
  }) async {
    requests.add((operation, Map.of(data)));
    if (operation == identityHeldOperation) {
      identityHeldOperation = null;
      identityEntered!.complete();
      await identityRelease!.future;
    }
    if (allowRequest != null && !await allowRequest()) {
      rejected.add(operation);
      throw const CallableFailure('cancelled');
    }
    switch (operation) {
      case 'getFamilyChatConfig':
        await onConfig?.call();
        if (offline) throw const CallableFailure('unavailable');
        return {
          'uid': 'child',
          'familyId': 'f',
          'epoch': 'epoch',
          'serverTime': 1000,
          'account': {'enabled': enabled, 'revision': 0},
          'policy': {
            'enabled': true,
            'revision': 0,
            'retention': 'week',
            'shortenings': [],
          },
          'members': [
            {'uid': 'child', 'role': 'child', 'displayName': 'Dziecko'},
            {'uid': 'mom', 'role': 'managingCaregiver', 'displayName': 'Mama'},
          ],
        };
      case 'fetchFamilyChatMessageStates':
        if (statesGate != null) await statesGate!.future;
        return {
          'messages': [
            for (final row in [message, ...sent.values])
              if ((data['ids'] as List).contains(row['id']) &&
                  (row['expiresAt'] as int) > 1000)
                jsonDecode(jsonEncode(row)),
          ],
          'serverTime': 1000,
          if (notificationConfig != null)
            'notificationConfig': notificationConfig,
        };
      case 'fetchFamilyChatConversations':
        return {'conversations': [], 'cursor': '', 'hasMore': false};
      case 'fetchFamilyChatShortcuts':
        return {'items': null, 'revision': 0, 'order': [], 'orderRevision': 0};
      case 'fetchFamilyChatMessages':
        final rows = data['targetUid'] == 'mom'
            ? [message, ...sent.values]
                  .where(
                    (row) =>
                        (row['sequence'] as int) > (data['after'] as int? ?? 0),
                  )
                  .toList()
            : <Map<String, dynamic>>[];
        return {
          'messages': rows,
          'cursor': rows.lastOrNull?['sequence'] ?? data['after'] ?? 0,
          'hasMore': false,
        };
      case 'acknowledgeFamilyChatMessages':
        for (final item in data['items'] as List) {
          if (item['read'] == true && failReadAck) {
            throw const CallableFailure('unavailable');
          }
          final receipt = (message['receipts'] as Map)['child'] as Map;
          receipt['deliveredAt'] ??= 1000;
          if (item['read'] == true) receipt['readAt'] ??= 1000;
        }
        return {
          'acknowledged': ['question'],
          'ignored': [],
        };
      case 'reserveFamilyChatOperations':
        return {
          'tickets': [
            {
              'id': 'ticket${++ticket}',
              'token': 'ticket$ticket',
              'expiresAt': 9000,
            },
          ],
        };
      case 'sendFamilyChatMessage':
        sendCount++;
        if (sendRejection != null) throw sendRejection!;
        final id = data['ticket'] as String;
        final value = sent.putIfAbsent(
          id,
          () => {
            'id': id,
            'text': data['text'],
            'kind': 'answer',
            'replyTo': data['replyTo'],
            'senderUid': 'child',
            'sequence': 2,
            'sentAt': 1000,
            'expiresAt': 9000,
            'receipts': {
              'mom': {'deliveredAt': null, 'readAt': null},
            },
          },
        );
        if (failSend) throw const CallableFailure('unavailable');
        await onSend?.call();
        return {'message': value};
    }
    throw StateError(operation);
  }
}

class _Presenter implements FamilyChatPushPresenter {
  final shown = <FamilyChatPushView>[];
  final cancelled = <FamilyChatNotice>[];
  final replyEffects = <(String, FamilyChatNotice)>[];
  bool failReplyUpdate = false;
  bool failCancel = false;
  int pendingCount = 0;
  @override
  Future<void> pending(
    FamilyChatPushView view, {
    required bool needsTicket,
  }) async {
    pendingCount++;
  }

  @override
  Future<void> show(FamilyChatPushView view) async {
    shown.add(view);
  }

  @override
  Future<void> cancel(FamilyChatNotice notice) async {
    replyEffects.add(('cancel', notice));
    if (failCancel) throw StateError('OS unavailable');
    cancelled.add(notice);
  }

  @override
  Future<void> replyCompleted(
    FamilyChatNotice notice,
    FamilyChatPushView view,
  ) async {
    replyEffects.add(('reply', notice));
    if (failReplyUpdate) throw StateError('OS update unavailable');
  }
}

/// Holds the final admission guard immediately before the Firestore writer.
class _GatedAdmissionDb extends FamilyChatDatabase {
  _GatedAdmissionDb() : super(NativeDatabase.memory());
  Completer<void>? admissionEntered, admissionRelease;
  int? _holdOnGuardCall;
  int _guardCalls = 0;

  void holdFinalReplyAdmission() {
    _guardCalls = 0;
    _holdOnGuardCall = 3;
    admissionEntered = Completer<void>();
    admissionRelease = Completer<void>();
  }

  @override
  Future<T?> withChatGuard<T>(
    Map<String, dynamic> expected,
    Future<T> Function() action,
  ) async {
    final holdOn = _holdOnGuardCall;
    if (holdOn != null && ++_guardCalls == holdOn) {
      _holdOnGuardCall = null;
      admissionEntered!.complete();
      await admissionRelease!.future;
    }
    return super.withChatGuard(expected, action);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final scope = jsonEncode(['child', 'f', 'epoch']);
  const data = {
    'type': 'familyChat',
    'uid': 'child',
    'familyId': 'f',
    'epoch': 'epoch',
    'messageId': 'question',
  };

  Future<
    ({
      FamilyChatDatabase db,
      _PushReads reads,
      _PushReceipts receipts,
      _PushWriter writer,
      _Presenter presenter,
      FamilyChatBackground worker,
      Map<String, dynamic> payload,
      void Function(String) setUid,
    })
  >
  prepareFirestoreReply({
    FamilyChatDatabase? database,
    Map<String, dynamic>? message,
    bool failReadAck = false,
  }) async {
    final db = database ?? FamilyChatDatabase(NativeDatabase.memory());
    if (database == null) addTearDown(db.close);
    final reads = _PushReads(
      message ??
          (jsonDecode(jsonEncode(_Api().message)) as Map)
              .cast<String, dynamic>(),
    );
    final receipts = _PushReceipts()..failReadAck = failReadAck;
    final writer = _PushWriter();
    final presenter = _Presenter();
    var uid = 'child';
    await db.activateChat(uid, scope, 'one');
    final localNow = DateTime.now().millisecondsSinceEpoch;
    await db.setMetadata('account:child', {
      ...await reads.fetchConfiguration(uid),
      '_observedLocalAt': localNow,
      '_serverOffset': 1000 - localNow,
      '_lastServerNow': 1000,
    });
    final worker = FamilyChatBackground(
      db: db,
      currentUid: () => uid,
      presenter: presenter,
      firestoreReads: reads,
      firestoreReceipts: receipts,
      firestoreWriter: writer,
    );
    expect(
      await worker.receive({...data, 'conversationId': 'direct_opaque'}),
      isTrue,
    );
    expect(presenter.shown, hasLength(1));
    return (
      db: db,
      reads: reads,
      receipts: receipts,
      writer: writer,
      presenter: presenter,
      worker: worker,
      payload: presenter.shown.single.payload,
      setUid: (next) => uid = next,
    );
  }

  FamilyRequest treatmentRequest({
    String senderUid = 'mom',
    String senderEpoch = 'm',
    String recipientUid = 'child',
    String recipientEpoch = 'epoch',
    FamilyRequestStatus status = FamilyRequestStatus.pending,
  }) => FamilyRequest(
    address: (familyId: 'f', requestId: 'request_good'),
    sender: (uid: senderUid, epoch: senderEpoch),
    recipient: (uid: recipientUid, epoch: recipientEpoch),
    createdAt: DateTime.fromMillisecondsSinceEpoch(900),
    expiresAt: DateTime.fromMillisecondsSinceEpoch(9000),
    status: status,
    details: const TreatmentRequestDetails(
      foodName: 'QA yogurt',
      quantity: 1.5,
      unit: 'portion',
      carbohydrates: 12,
    ),
  );

  test(
    'foreground treatment lookup is independent of the active chat',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'stamp');
      final base = {
        ..._Api().message,
        'kind': 'lowTreatment',
        'expiresAt': 9000,
        'treatment': {'validUntil': 6000},
      };
      await db.saveMessage(scope, 'mom', {
        ...base,
        'id': 'pending',
      }, serverNow: 1000);
      await db.saveMessage(scope, 'dad', {
        ...base,
        'id': 'other',
      }, serverNow: 1000);
      await db.saveMessage(scope, 'mom', {
        ...base,
        'id': 'expired',
        'treatment': {'validUntil': 1000},
      }, serverNow: 1000);
      await db.saveMessage(scope, 'mom', {
        ...base,
        'id': 'confirmed',
        'treatmentResult': {'status': 'confirmed'},
      }, serverNow: 1000);
      await db.saveMessage(scope, 'mom', {
        ...base,
        'id': 'outgoing',
        'senderUid': 'child',
      }, serverNow: 1000);

      expect(
        (await db.pendingIncomingTreatments(
          scope,
          'child',
          1000,
        )).map((row) => row['id']),
        unorderedEquals(['pending', 'other']),
      );
    },
  );

  test(
    'push checks the Firestore conversation before presenting and acknowledging',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'stamp');
      final presenter = _Presenter();
      final reads = _PushReads(_Api().message);
      final receipts = _PushReceipts();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: reads,
        firestoreReceipts: receipts,
      );

      expect(
        await worker.receive({...data, 'conversationId': 'direct_wrong'}),
        false,
      );
      expect(presenter.shown, isEmpty);
      expect(receipts.acknowledged, isEmpty);
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        true,
      );
      expect(reads.requestedConversations, ['direct_wrong', 'direct_opaque']);
      expect(receipts.acknowledged.single, [
        {
          'messageId': 'question',
          'read': false,
          'conversationId': 'direct_opaque',
        },
      ]);
      expect(presenter.shown, hasLength(1));
      expect(presenter.shown.single.payload['conversationId'], 'direct_opaque');
    },
  );

  test(
    'a Firestore push cannot show or acknowledge after an account switch',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'stamp');
      var uid = 'child';
      final reads = _PushReads(_Api().message)..afterRead = () => uid = 'other';
      final receipts = _PushReceipts();
      final presenter = _Presenter();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => uid,
        presenter: presenter,
        firestoreReads: reads,
        firestoreReceipts: receipts,
      );

      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        isFalse,
      );
      expect(presenter.shown, isEmpty);
      expect(receipts.acknowledged, isEmpty);
    },
  );
  test('Firestore push stays quiet while its conversation is open', () async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.activateChat('child', scope, 'stamp');
    final presenter = _Presenter();
    final receipts = _PushReceipts();
    final worker = FamilyChatBackground(
      db: db,
      currentUid: () => 'child',
      presenter: presenter,
      firestoreReads: _PushReads(_Api().message),
      firestoreReceipts: receipts,
      shouldPresent: (target) => target != 'mom',
    );

    expect(
      await worker.receive({...data, 'conversationId': 'direct_opaque'}),
      isTrue,
    );
    expect(presenter.shown, isEmpty);
    expect(await db.unread(scope, 'child'), {'count': 1, 'senderUid': 'mom'});
    expect(receipts.acknowledged.single.single, {
      'messageId': 'question',
      'read': false,
      'conversationId': 'direct_opaque',
    });
  });

  test(
    'a retired treatment message does not show or acknowledge a push',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'stamp');
      final presenter = _Presenter();
      final receipts = _PushReceipts();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: _PushReads({..._Api().message, 'kind': 'lowTreatment'}),
        firestoreReceipts: receipts,
      );
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        isFalse,
      );
      expect(presenter.shown, isEmpty);
      expect(receipts.acknowledged, isEmpty);
    },
  );

  test('read questions can retry until a reply or access withdrawal', () async {
    final previousPlatform = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    addTearDown(
      () => SharedPreferencesAsyncPlatform.instance = previousPlatform,
    );
    final inbox = NotificationInboxStore();
    final db = FamilyChatDatabase(NativeDatabase.memory(), null, inbox);
    addTearDown(db.close);
    final presenter = _Presenter();
    var uid = 'child';
    await db.activateChat(uid, scope, 'one');
    final worker = FamilyChatBackground(
      db: db,
      currentUid: () => uid,
      presenter: presenter,
      firestoreReads: _PushReads(_Api().message),
      firestoreReceipts: _PushReceipts(),
    );
    expect(
      await worker.receive({...data, 'conversationId': 'direct_opaque'}),
      isTrue,
    );
    final event = AndroidFamilyChatPresenter.messageEvent(
      presenter.shown.single,
    );
    final createdAt = DateTime.now();
    final entry = NotificationInboxEntry.fromEvent(
      event,
      id: event.id,
      createdAt: createdAt,
      retryAt: createdAt.add(const Duration(minutes: 5)),
      retriesRemaining: 2,
    );
    expect(await inbox.put(entry), isTrue);
    var retries = 0;
    Future<void> retry() => withAuthorizedFamilyChatRetry(
      db: db,
      currentUid: () => uid,
      entry: entry,
      event: event,
      deliver: () async {
        retries++;
      },
    );

    await db.queueReceipt(scope, 'question', true);
    await db.markLocallyReadNotificationsForCancellation(scope);
    expect(await db.historyCancellationIntents(scope), isEmpty);
    await retry();
    expect(retries, 1);

    uid = 'someone-else';
    await retry();
    expect(retries, 1);
    uid = 'child';
    await db.saveMessage(scope, 'mom', {
      'id': 'sdk-answer',
      'kind': 'answer',
      'senderUid': uid,
      'replyTo': 'question',
      'text': 'Mam',
      'sentAt': 1000,
      'sequence': 2,
    }, serverNow: 1000);
    await retry();
    expect(retries, 1);
  });

  test(
    'reading schedules tray cleanup and recovers older read notices',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final notice = familyChatNotice(scope, 'question');
      await db.activateChat('child', scope, 'one');
      await db.rememberNotification(scope, notice.id, 'one', tag: notice.tag);
      await db.queueReceipt(scope, 'question', false);
      expect(await db.historyCancellationIntents(scope), isEmpty);

      await db.queueReceipt(scope, 'question', true);
      await db.markMessageNotificationForCancellation(scope, 'question');
      expect(await db.historyCancellationIntents(scope), [notice]);

      await db.confirmCancelled(notice);
      await db.rememberNotification(scope, notice.id, 'one', tag: notice.tag);
      await db.markLocallyReadNotificationsForCancellation(scope);
      expect(await db.historyCancellationIntents(scope), [notice]);
    },
  );
  test(
    'foreground recovery presents a saved push before flushing its receipt',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final reads = _PushReads(_Api().message);
      final presenter = _Presenter();
      addTearDown(db.close);
      await db.saveMessage(scope, 'mom', reads.message, serverNow: 1000);
      await db.queueReceipt(scope, 'question', false);
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        notificationPresenter: presenter,
        loadHistoryWhenHidden: false,
      );
      addTearDown(session.dispose);

      await session.start(foreground: true);

      expect(presenter.shown.single.message['id'], 'question');
      expect(await db.receipts(scope), hasLength(1));
      expect((await db.receipts(scope)).single.read<int>('is_read'), 0);
      expect(session.unreadCount, 1);
    },
  );

  test('notification reply updates the running chat badge offline', () async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final state = await prepareFirestoreReply(database: db);
    await db.saveMessage(scope, 'mom', {
      ...state.reads.message,
      'id': 'other',
      'sequence': 2,
    }, serverNow: 1000);
    final session = FamilyChatSession(
      uid: 'child',
      db: db,
      isCurrentAccount: () => true,
    );
    addTearDown(session.dispose);
    await session.start(foreground: true);
    expect(session.unreadCount, 2);

    final badgeChanged = Completer<void>();
    session.addListener(() {
      if (session.unreadCount == 1 && !badgeChanged.isCompleted) {
        badgeChanged.complete();
      }
    });
    state.writer.failure = TimeoutException('SDK response is pending offline');
    expect(await state.worker.reply(state.payload, 'Mam'), isTrue);
    await badgeChanged.future.timeout(const Duration(seconds: 2));
    expect(await db.locallyRead(scope, 'question'), isTrue);
    expect(await db.locallyRead(scope, 'other'), isFalse);
  });

  test(
    'foreground sync presents incoming questions and answers without push',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final reads = _PushReads(_Api().message);
      reads.historyMessages = [Map<String, dynamic>.from(reads.message)];
      final presenter = _Presenter();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        notificationPresenter: presenter,
        loadHistoryWhenHidden: true,
      );
      addTearDown(db.close);
      addTearDown(session.dispose);
      await session.start(foreground: true);
      expect(presenter.shown.map((view) => view.message['kind']), ['question']);

      reads.message
        ..['id'] = 'answer'
        ..['kind'] = 'answer'
        ..['sequence'] = 2;
      reads.historyMessages = [
        Map<String, dynamic>.from(_Api().message),
        Map<String, dynamic>.from(reads.message),
      ];
      await session.synchronize();
      expect(presenter.shown.map((view) => view.message['kind']), [
        'question',
        'answer',
      ]);
    },
  );

  test(
    'retention shortening durably cancels a notice and suppresses late delivery',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'chat-retention-notice-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/chat.sqlite');
      final first = FamilyChatDatabase(NativeDatabase(file));
      final api = _Api();
      api.message['expiresAt'] = 3 * 86400000;
      final notice = familyChatNotice(scope, 'question');
      final legacy = (id: 8042, tag: notice.tag);
      final otherScope = jsonEncode(['other', 'f', 'epoch']);
      final other = familyChatNotice(otherScope, 'question');
      await first.saveMessage(scope, 'mom', api.message);
      await first.saveMessage(otherScope, 'mom', api.message);
      await first.rememberNotification(
        scope,
        legacy.id,
        'one',
        tag: legacy.tag,
      );
      await first.rememberNotification(
        otherScope,
        other.id,
        'other',
        tag: other.tag,
      );
      await first.applyRetention(scope, {
        'revision': 1,
        'retention': 'day',
        'shortenings': [
          {'revision': 1, 'days': 1},
        ],
      });
      expect(await first.historyCancellationIntents(scope), [legacy]);
      expect(await first.historyCancellationIntents(otherScope), isEmpty);
      await FamilyChatNotificationPlatform.cancel(
        first,
        [legacy],
        operation: (_) async => throw StateError('OS unavailable'),
        keepTrying: () => false,
      );
      await first.close();

      final db = FamilyChatDatabase(NativeDatabase(file));
      addTearDown(db.close);
      final outstanding = await db.historyCancellationIntents(scope);
      expect(outstanding, [legacy]);
      final cancelled = <FamilyChatNotice>[];
      await FamilyChatNotificationPlatform.cancel(
        db,
        outstanding,
        operation: (notice) async => cancelled.add(notice),
      );
      expect(cancelled, [legacy]);
      expect(await db.historyCancellationIntents(scope), isEmpty);
      expect(await db.hasCancellationIntent(other), true);
      await db.confirmCancelled(other);
      await db.activateChat('child', scope, 'two');
      final presenter = _Presenter();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
      );
      await worker.receive(data);
      expect(presenter.shown, isEmpty);
    },
  );

  test(
    'an authoritative own read cancels an old notice and stale fetch cannot show it again',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api();
      final notice = familyChatNotice(scope, 'question');
      await db.activateChat('child', scope, 'one');
      await db.saveMessage(scope, 'mom', api.message);
      await db.rememberNotification(scope, notice.id, 'one', tag: notice.tag);
      for (var sequence = 2; sequence <= 52; sequence++) {
        await db.saveMessage(scope, 'mom', {
          ...api.message,
          'id': 'later-$sequence',
          'sequence': sequence,
        });
      }
      expect(
        (await db.messages(scope, 'mom')).any((row) => row['id'] == 'question'),
        false,
      );
      expect(await db.notificationMessageIds(scope, 'mom'), ['question']);
      await db.saveMessage(scope, 'mom', {
        ...api.message,
        'receipts': {
          'child': {'readAt': null},
          'other': {'readAt': 1001},
        },
      });
      expect(await db.historyCancellationIntents(scope), isEmpty);
      await db.saveMessage(scope, 'mom', {
        ...api.message,
        'receipts': {
          'child': {'readAt': 1001},
        },
      });
      expect(await db.historyCancellationIntents(scope), [notice]);
      expect(
        await db.prepareNotification(await db.activeChat(), notice),
        false,
      );
      await db.confirmCancelled(notice);
      final presenter = _Presenter();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: _PushReads(api.message),
        firestoreReceipts: _PushReceipts(),
      );
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        isTrue,
      );
      expect(presenter.shown, isEmpty);
      expect(
        (await db.message(scope, 'question'))?['receipts']?['child']?['readAt'],
        1001,
      );
    },
  );
  test(
    'message IDs and tags stay scoped and match cancellation after restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'family-chat-notice-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/chat.sqlite');
      final db = FamilyChatDatabase(NativeDatabase(file));
      final presenter = _Presenter();
      await db.activateChat('child', scope, 'one');
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: _PushReads(_Api().message),
        firestoreReceipts: _PushReceipts(),
      );
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        isTrue,
      );
      final shown = presenter.shown.single;
      final event = AndroidFamilyChatPresenter.messageEvent(shown);
      final notice = familyChatNotice(scope, 'question');
      expect((id: event.id, tag: event.tag), notice);
      expect(event.toPayload()['messageId'], 'question');
      expect(event.toPayload()['scope'], scope);
      expect(familyChatNotice(scope, 'another-question').id, isNot(notice.id));
      expect(
        familyChatNotice(jsonEncode(['other', 'f', 'epoch']), 'question').id,
        isNot(notice.id),
      );
      await db.close();

      final reopened = FamilyChatDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      expect(await reopened.cancellationIntents(), [notice]);
      expect(familyChatNotice(scope, 'question'), notice);
    },
  );
  for (final delayed in ['config', 'states']) {
    test('near-expiry instruction accounts for delayed $delayed', () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'stamp');
      final api = _Api(), presenter = _Presenter();
      api.message['kind'] = 'lowTreatment';
      api.message['treatment'] = {'validUntil': 1050};
      if (delayed == 'config') {
        api.onConfig = () =>
            Future<void>.delayed(const Duration(milliseconds: 80));
      }
      if (delayed == 'states') {
        api.statesGate = Completer<void>();
        Timer(const Duration(milliseconds: 80), api.statesGate!.complete);
      }
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        clock: () => DateTime(2000),
      );
      final received = await worker.receive(data);
      expect(received, false);
      expect(presenter.shown, isEmpty);
    });
  }
  test('revocation before the Firestore reply blocks the write', () async {
    final state = await prepareFirestoreReply();
    await state.db.fence.revokeAccount('child');
    expect(await state.worker.reply(state.payload, 'Mam'), false);
    expect(state.writer.sent, isEmpty);
  });
  test(
    'offline watch reply is confirmed after reconnect with one Firestore ID',
    () async {
      final state = await prepareFirestoreReply();
      state.writer
        ..sendEntered = Completer<void>()
        ..sendCompletion = Completer<void>();
      final reply = state.worker.reply(state.payload, 'Mam');
      await state.writer.sendEntered!.future.timeout(
        const Duration(seconds: 2),
      );
      expect(state.writer.sent, hasLength(1));
      final messageId = state.writer.sent.single['messageId'];
      expect(
        (await state.db.metadata('notificationReply:$scope:question'))?['id'],
        messageId,
      );
      // Another RemoteInput callback while SDK confirmation is pending cannot
      // reserve a second document for this question.
      expect(await state.worker.reply(state.payload, 'Nie mam'), false);
      state.writer.sendCompletion!.complete(); // network restored; SDK confirms
      expect(await reply, true);
      expect(state.writer.sent, hasLength(1));
      expect(state.writer.sent.single['messageId'], messageId);
      expect(await state.db.locallyRead(scope, 'question'), true);
      expect(state.presenter.cancelled, [familyChatNotice(scope, 'question')]);
    },
  );
  test(
    'rollout disabled worker cannot fetch, present or reply and upgrade cleanup closes the old guard',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api(), presenter = _Presenter();
      await db.activateChat('child', scope, 'one');
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        rolloutEnabled: false,
      );
      api.offline = true;
      expect(await worker.receive(data), false);
      expect(await worker.reply({'type': 'familyChat'}, 'Mam'), false);
      await routeFamilyFirebaseMessage(
        const RemoteMessage(data: data),
        initialize: () async {
          throw StateError('Firebase initialization unavailable');
        },
        chat: (_) => disableFamilyChatRollout(db),
        meal: (_) async {
          fail('Chat must not use the meal handler');
        },
      );
      expect((await db.activeChat())['enabled'], false);
      expect(presenter.shown, isEmpty);
      expect(api.sent, isEmpty);
    },
  );
  test(
    'a visible conversation receives cache and delivery ACK without an OS alert',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api(), presenter = _Presenter();
      final receipts = _PushReceipts();
      await db.activateChat('child', scope, 'one');
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        shouldPresent: (target) => target != 'mom',
        firestoreReads: _PushReads(api.message),
        firestoreReceipts: receipts,
      );
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        isTrue,
      );
      expect(presenter.shown, isEmpty);
      expect((await db.messages(scope, 'mom')).single['id'], 'question');
      expect(receipts.acknowledged.single.single['read'], isFalse);
    },
  );
  test(
    'push fetches authorized content, caches before delivered ACK, and deduplicates OS display',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api(), presenter = _Presenter();
      await db.activateChat('child', scope, 'one');
      final receipts = _PushReceipts()
        ..beforeAcknowledge = () async {
          expect(
            (await db.messages(scope, 'mom')).single['text'],
            'Masz śniadanie?',
          );
        };
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: _PushReads(api.message),
        firestoreReceipts: receipts,
      );
      final reference = {...data, 'conversationId': 'direct_opaque'};
      expect(await worker.receive(reference), isTrue);
      expect(await worker.receive(reference), isTrue);
      expect(presenter.shown.length, 1);
      expect(
        (await db.messages(scope, 'mom')).single['text'],
        'Masz śniadanie?',
      );
      expect(
        receipts.acknowledged
            .expand((items) => items)
            .map((item) => item['read']),
        everyElement(isFalse),
      );
    },
  );
  for (final condition in ['off', 'wrongUid', 'wrongEpoch', 'expired']) {
    test('push refuses unauthorized or expired content: $condition', () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api(), presenter = _Presenter();
      await db.activateChat('child', scope, 'one');
      final reads = _PushReads(api.message)..enabled = condition != 'off';
      final receipts = _PushReceipts();
      if (condition == 'expired') api.message['expiresAt'] = 999;
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => condition == 'wrongUid' ? 'mom' : 'child',
        presenter: presenter,
        firestoreReads: reads,
        firestoreReceipts: receipts,
      );
      expect(
        await worker.receive({
          ...data,
          'conversationId': 'direct_opaque',
          if (condition == 'wrongEpoch') 'epoch': 'other',
        }),
        false,
      );
      expect(presenter.shown, isEmpty);
      expect(await db.messages(scope, 'mom'), isEmpty);
      expect(receipts.acknowledged, isEmpty);
    });
  }
  test(
    'family request pushes reject missing or malformed IDs before request lookup',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.activateChat('child', scope, 'one');
      for (final requestId in <String?>[null, 'bad/request']) {
        final message = Map<String, dynamic>.from(_Api().message)
          ..['kind'] = 'familyRequest';
        if (requestId == null) {
          message.remove('requestId');
        } else {
          message['requestId'] = requestId;
        }
        final reads = _PushReads(message);
        final receipts = _PushReceipts();
        final presenter = _Presenter();
        final worker = FamilyChatBackground(
          db: db,
          currentUid: () => 'child',
          presenter: presenter,
          firestoreReads: reads,
          firestoreReceipts: receipts,
        );

        expect(
          await worker.receive({...data, 'conversationId': 'direct_opaque'}),
          false,
          reason: 'requestId=$requestId',
        );
        expect(reads.messageStateReadCount, 1);
        expect(reads.firestoreAccessCount, 0);
        expect(presenter.shown, isEmpty);
        expect(await db.messages(scope, 'mom'), isEmpty);
        expect(await db.receipts(scope), isEmpty);
        expect(receipts.acknowledgeCallCount, 0);
        expect(receipts.acknowledged, isEmpty);
      }
    },
  );
  test('pending treatment request details are shown and acknowledged', () async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.activateChat('child', scope, 'one');
    final message = Map<String, dynamic>.from(_Api().message)
      ..['kind'] = 'familyRequest'
      ..['requestId'] = 'request_good';
    final reads = _PushReads(message);
    final receipts = _PushReceipts();
    final presenter = _Presenter();
    final requests = _PushFamilyRequestDatabase(treatmentRequest());
    final worker = FamilyChatBackground(
      db: db,
      currentUid: () => 'child',
      presenter: presenter,
      firestoreReads: reads,
      firestoreReceipts: receipts,
      requestDatabase: requests,
    );

    expect(
      await worker.receive({...data, 'conversationId': 'direct_opaque'}),
      true,
    );
    expect(requests.addresses, [
      (familyId: 'f', requestId: 'request_good'),
    ]);
    expect(presenter.shown, hasLength(1));
    expect(presenter.shown.single.message['requestTreatment'], {
      'foodName': 'QA yogurt',
      'quantity': 1.5,
      'unit': 'portion',
      'carbs': 12,
    });
    expect(presenter.shown.single.message['requestExpiresAt'], 9000);
    expect(receipts.acknowledgeCallCount, 1);
    expect(receipts.acknowledged.single.single['read'], false);
  });
  test('family request sender mismatch and closed request are rejected', () async {
    for (final request in [
      treatmentRequest(senderUid: 'other', senderEpoch: 'other-epoch'),
      treatmentRequest(status: FamilyRequestStatus.confirmed),
    ]) {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      await db.activateChat('child', scope, 'one');
      final message = Map<String, dynamic>.from(_Api().message)
        ..['kind'] = 'familyRequest'
        ..['requestId'] = 'request_good';
      final reads = _PushReads(message);
      final receipts = _PushReceipts();
      final presenter = _Presenter();
      final requests = _PushFamilyRequestDatabase(request);
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => 'child',
        presenter: presenter,
        firestoreReads: reads,
        firestoreReceipts: receipts,
        requestDatabase: requests,
      );

      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        false,
      );
      expect(requests.addresses, [
        (familyId: 'f', requestId: 'request_good'),
      ]);
      expect(await db.messages(scope, 'mom'), isEmpty);
      expect(await db.receipts(scope), isEmpty);
      expect(presenter.shown, isEmpty);
      expect(receipts.acknowledgeCallCount, 0);
      expect(receipts.acknowledged, isEmpty);
      await db.close();
    }
  });
  test(
    'a late UID switch during content fetch cannot cache or show the old message',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _Api(), presenter = _Presenter();
      var uid = 'child';
      await db.activateChat(uid, scope, 'one');
      api.statesGate = Completer<void>();
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => uid,
        presenter: presenter,
      );
      final receiving = worker.receive(data);
      await Future<void>.delayed(Duration.zero);
      uid = 'mom';
      await db.deactivateChat();
      api.statesGate!.complete();
      expect(await receiving, false);
      expect(presenter.shown, isEmpty);
      expect(await db.messages(scope, 'mom'), isEmpty);
    },
  );
  test(
    'watch reply keeps one ID across duplicate callbacks and lost SDK response',
    () async {
      final state = await prepareFirestoreReply();
      state.writer.failure = TimeoutException('SDK response was lost');
      expect(await state.worker.reply(state.payload, 'Mam'), true);
      final messageId = state.writer.sent.single['messageId'];
      expect(
        (await state.db.metadata('notificationReply:$scope:question'))?['id'],
        messageId,
      );
      state.writer.failure = null;
      expect(await state.worker.reply(state.payload, 'Mam'), false);
      expect(await state.worker.reply(state.payload, 'Nie mam'), false);
      expect(state.writer.sent, hasLength(1));
      expect(state.writer.sent.single['messageId'], messageId);
      expect(await state.db.locallyRead(scope, 'question'), true);
      expect(state.presenter.cancelled, isEmpty);
      final pendingRead = await state.db.receipts(scope);
      expect(pendingRead, hasLength(1));
      expect(pendingRead.single.read<int>('is_read'), 1);
    },
  );
  test('confirmed reply closes the notice even if read ACK fails', () async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reads = _PushReads(_Api().message);
    final receipts = _PushReceipts()..failReadAck = true;
    final writer = _PushWriter();
    final presenter = _Presenter();
    await db.activateChat('child', scope, 'one');
    final localNow = DateTime.now().millisecondsSinceEpoch;
    await db.setMetadata('account:child', {
      'uid': 'child',
      'familyId': 'f',
      'epoch': 'epoch',
      'serverTime': 1000,
      'account': {'enabled': true, 'offGeneration': 0},
      'policy': {'enabled': true, 'offGeneration': 0, 'retention': 'week'},
      'members': [
        {
          'uid': 'child',
          'role': 'child',
          'displayName': 'Dziecko',
          'epoch': 'epoch',
        },
        {
          'uid': 'mom',
          'role': 'managingCaregiver',
          'displayName': 'Mama',
          'epoch': 'm',
        },
      ],
      '_observedLocalAt': localNow,
      '_serverOffset': 1000 - localNow,
      '_lastServerNow': 1000,
    });
    final worker = FamilyChatBackground(
      db: db,
      currentUid: () => 'child',
      presenter: presenter,
      firestoreReads: reads,
      firestoreReceipts: receipts,
      firestoreWriter: writer,
    );
    expect(
      await worker.receive({...data, 'conversationId': 'direct_opaque'}),
      isTrue,
    );
    expect(presenter.shown, hasLength(1));
    final payload = presenter.shown.single.payload;
    expect(await worker.reply(payload, 'Mam'), isTrue);
    expect(writer.sent, hasLength(1));
    expect(writer.sent.single['text'], 'Mam');
    final notice = familyChatNotice(scope, 'question');
    expect(presenter.cancelled, [notice]);
    expect(await db.locallyRead(scope, 'question'), isTrue);
    final pendingReceipts = await db.receipts(scope);
    expect(pendingReceipts, hasLength(1));
    expect(pendingReceipts.single.read<String>('id'), 'question');
    expect(pendingReceipts.single.read<int>('is_read'), 1);
    expect(receipts.acknowledged, [
      [
        {
          'messageId': 'question',
          'read': false,
          'conversationId': 'direct_opaque',
        },
      ],
    ]);
    expect(await db.historyCancellationIntents(scope), isEmpty);
  });

  test('a UID switch after writer.send does not show a reply update', () async {
    final state = await prepareFirestoreReply();
    state.writer
      ..sendEntered = Completer<void>()
      ..sendCompletion = Completer<void>();
    final reply = state.worker.reply(state.payload, 'Mam');
    await state.writer.sendEntered!.future.timeout(const Duration(seconds: 2));
    state.setUid('other');
    state.writer.sendCompletion!.complete();
    expect(await reply, true);
    expect(state.writer.sent, hasLength(1));
    expect(state.presenter.cancelled, isEmpty);
    expect(await state.db.locallyRead(scope, 'question'), false);
  });

  group('RemoteInput reply admission before Firestore writer', () {
    Future<
      ({
        _GatedAdmissionDb db,
        FamilyChatBackground worker,
        _PushWriter writer,
        Map<String, dynamic> payload,
        void Function(String) setUid,
      })
    >
    preparedReply() async {
      final db = _GatedAdmissionDb();
      addTearDown(db.close);
      final reads = _PushReads(_Api().message);
      final receipts = _PushReceipts();
      final writer = _PushWriter();
      final presenter = _Presenter();
      var uid = 'child';
      await db.activateChat('child', scope, 'one');
      final localNow = DateTime.now().millisecondsSinceEpoch;
      await db.setMetadata('account:child', {
        'uid': 'child',
        'familyId': 'f',
        'epoch': 'epoch',
        'serverTime': 1000,
        'account': {'enabled': true, 'offGeneration': 0},
        'policy': {'enabled': true, 'offGeneration': 0, 'retention': 'week'},
        'members': [
          {
            'uid': 'child',
            'role': 'child',
            'displayName': 'Dziecko',
            'epoch': 'epoch',
          },
          {
            'uid': 'mom',
            'role': 'managingCaregiver',
            'displayName': 'Mama',
            'epoch': 'm',
          },
        ],
        '_observedLocalAt': localNow,
        '_serverOffset': 1000 - localNow,
        '_lastServerNow': 1000,
      });
      final worker = FamilyChatBackground(
        db: db,
        currentUid: () => uid,
        presenter: presenter,
        firestoreReads: reads,
        firestoreReceipts: receipts,
        firestoreWriter: writer,
      );
      expect(
        await worker.receive({...data, 'conversationId': 'direct_opaque'}),
        true,
      );
      expect(presenter.shown, hasLength(1));
      return (
        db: db,
        worker: worker,
        writer: writer,
        payload: presenter.shown.single.payload,
        setUid: (next) => uid = next,
      );
    }

    Future<({bool result, _PushWriter writer})> heldReply(
      Future<void> Function(_GatedAdmissionDb db, void Function(String) setUid)
      whileHeld,
    ) async {
      final state = await preparedReply();
      state.db.holdFinalReplyAdmission();
      final done = state.worker.reply(state.payload, 'Mam');
      try {
        await state.db.admissionEntered!.future.timeout(
          const Duration(seconds: 5),
        );
        await whileHeld(state.db, state.setUid);
      } finally {
        if (!state.db.admissionRelease!.isCompleted) {
          state.db.admissionRelease!.complete();
        }
      }
      return (result: await done, writer: state.writer);
    }

    test('unchanged admission still sends once (control)', () async {
      final result = await heldReply((_, _) async {});
      expect(result.result, true);
      expect(result.writer.sent, hasLength(1));
      expect(result.writer.sent.single['text'], 'Mam');
    });

    test('local OFF before the final writer admission sends nothing', () async {
      final result = await heldReply((db, _) async {
        await db.fence.revokeAccount('child');
      });
      expect(result.result, false);
      expect(result.writer.sent, isEmpty);
    });

    test(
      'OFF then ON with a new stamp before admission sends nothing',
      () async {
        final result = await heldReply((db, _) async {
          final token = await db.fence.revokeAccount('child');
          expect(await db.fence.clearAccountRevocation('child', token), true);
          final version = (await db.fence.read())['version'] as String;
          expect(await db.fence.activate(version, 'child', scope, 'two'), true);
          expect((await db.fence.read())['stamp'], 'two');
        });
        expect(result.result, false);
        expect(result.writer.sent, isEmpty);
      },
    );

    test('account switch before writer admission sends nothing', () async {
      final result = await heldReply((_, setUid) async => setUid('other'));
      expect(result.result, false);
      expect(result.writer.sent, isEmpty);
    });

    test(
      'durable history clear before writer admission sends nothing',
      () async {
        final result = await heldReply((db, _) async {
          await db.observeHistoryGeneration(scope, 1);
          expect(await db.historyAllows(scope, 0), false);
        });
        expect(result.result, false);
        expect(result.writer.sent, isEmpty);
      },
    );

    test(
      'guarded read catches account switch before writer admission',
      () async {
        final result = await heldReply((_, setUid) async => setUid('other'));
        expect(result.result, false);
        expect(result.writer.sent, isEmpty);
      },
    );

    test(
      'guarded read catches same-UID OFF->ON before writer admission',
      () async {
        final result = await heldReply((db, _) async {
          final token = await db.fence.revokeAccount('child');
          expect(await db.fence.clearAccountRevocation('child', token), true);
          final version = (await db.fence.read())['version'] as String;
          expect(await db.fence.activate(version, 'child', scope, 'two'), true);
          expect((await db.fence.read())['stamp'], 'two');
        });
        expect(result.result, false);
        expect(result.writer.sent, isEmpty);
      },
    );
  });

  test(
    'successful Firestore reply marks read and cancels its notice',
    () async {
      final state = await prepareFirestoreReply();
      final notice = familyChatNotice(scope, 'question');
      expect(await state.worker.reply(state.payload, 'Mam'), true);
      expect(state.writer.sent, hasLength(1));
      expect(state.presenter.cancelled, [notice]);
      expect(await state.db.locallyRead(scope, 'question'), true);
      expect(await state.db.historyCancellationIntents(scope), isEmpty);
    },
  );

  test(
    'an already synchronized answer blocks a stale notification action',
    () async {
      final state = await prepareFirestoreReply();
      await state.db.saveMessage(scope, 'mom', {
        ...state.reads.message,
        'id': 'from-other-device',
        'kind': 'answer',
        'senderUid': 'child',
        'replyTo': 'question',
      });
      expect(await state.worker.reply(state.payload, 'Nie mam'), false);
      expect(state.writer.sent, isEmpty);
      expect(await state.db.historyCancellationIntents(scope), [
        familyChatNotice(scope, 'question'),
      ]);
    },
  );
  test(
    'RemoteInput preserves exactly zero, one and several proposed answers and redacts lock screen',
    () async {
      final api = _Api();
      final config = await api.call('getFamilyChatConfig', {});
      for (final answers in [
        <String>[],
        ['Mam'],
        ['Mam', 'Nie mam'],
        ['Mam', 'Nie mam', 'Kupię'],
      ]) {
        final view = FamilyChatPushView(
          {'uid': 'child', 'scope': scope, 'stamp': 'one'},
          config,
          {...api.message, 'answers': answers},
          'mom',
        );
        final details = AndroidFamilyChatPresenter.messageEvent(
          view,
        ).toAndroidNotificationDetails();
        final actions = details.actions!;
        final reply = actions.singleWhere(
          (action) => action.id == 'family_chat_reply',
        );
        expect(reply.inputs.single.choices, answers);
        expect(reply.allowGeneratedReplies, false);
        expect(
          actions.where((action) => action.id != reply.id).map((a) => a.title),
          answers,
        );
        expect(details.visibility, NotificationVisibility.private);
        expect(details.onlyAlertOnce, true);
        expect(details.tag, view.notice.tag);
        expect(details.importance, Importance.high);
        expect(details.priority, Priority.high);
        expect(details.category, AndroidNotificationCategory.message);
        expect(details.styleInformation, isA<MessagingStyleInformation>());
        final completed = AndroidFamilyChatPresenter.replyCompletedEvent(
          view.notice,
          view,
        );
        final completedDetails = completed.toAndroidNotificationDetails();
        expect(completed.id, view.notice.id);
        expect(completedDetails.tag, view.notice.tag);
        expect(completedDetails.silent, true);
        expect(
          completedDetails.timeoutAfter,
          familyChatReplyAcknowledgmentTimeoutMs,
        );
        expect(completedDetails.actions, isEmpty);
        expect(completedDetails.styleInformation, isNull);
      }
    },
  );
  test(
    'direct answer resolves its index against the cached question',
    () async {
      final message = Map<String, dynamic>.from(_Api().message)
        ..['answers'] = ['Mam', 'Nie mam', 'Kupię'];
      final state = await prepareFirestoreReply(message: message);
      expect(
        await state.worker.reply(state.payload, '', answerIndex: 3),
        isFalse,
      );
      expect(
        await state.worker.reply(state.payload, '', answerIndex: 2),
        isTrue,
      );
      expect(state.writer.sent.single['text'], 'Kupię');
    },
  );

  test('pending reply keeps the original Android channel defaults', () {
    const event = FamilyChatNotificationEvent(
      id: 8042,
      tag: 'pending-reply',
      title: 'Pending reply',
      body: 'Reply queued',
      payload: {'type': 'familyChat'},
    );
    final details = event.toAndroidNotificationDetails();
    expect(details.channelId, 'family_chat_messages');
    expect(details.tag, event.tag);
    expect(details.visibility, NotificationVisibility.private);
    expect(details.onlyAlertOnce, true);
    expect(details.importance, Importance.defaultImportance);
    expect(details.priority, Priority.defaultPriority);
    expect(details.category, isNull);
    expect(details.styleInformation, isNull);
    expect(details.channelDescription, isNull);
    expect(details.actions, isNull);
    expect(details.timeoutAfter, isNull);
    expect(details.silent, false);
  });

  group('B1 shared reply policy', () {
    // Low-treatment notifications are deliberately excluded from RemoteInput
    // admission; they cannot be turned into generic chat answers.
    for (final input in ['Zjem', 'Nie mam', "I'll eat it", "I don't have it"]) {
      test(
        'lowTreatment promise "$input" is not a RemoteInput reply',
        () async {
          final message = Map<String, dynamic>.from(_Api().message)
            ..['kind'] = 'lowTreatment'
            ..['text'] = '2 × Candy · 6.5 g WW · zapis 7 g'
            ..['answers'] = <String>[]
            ..['treatment'] = {
              'foodName': 'Candy',
              'quantity': 2,
              'unit': 'piece',
              'gramsPerUnit': 5,
              'carbsPer100g': 65,
              'carbsPerUnit': 3.25,
              'carbs': 6.5,
              'deliveryCarbs': 7,
              'validUntil': 9500,
            };
          final db = FamilyChatDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final reads = _PushReads(message);
          final receipts = _PushReceipts();
          final writer = _PushWriter();
          final presenter = _Presenter();
          await db.activateChat('child', scope, 'one');
          final worker = FamilyChatBackground(
            db: db,
            currentUid: () => 'child',
            presenter: presenter,
            firestoreReads: reads,
            firestoreReceipts: receipts,
            firestoreWriter: writer,
          );
          expect(
            await worker.receive({...data, 'conversationId': 'direct_opaque'}),
            false,
          );
          expect(presenter.shown, isEmpty);
          expect(receipts.acknowledged, isEmpty);
          expect(writer.sent, isEmpty);
        },
      );
    }

    test('a known writer failure never permits a second reply ID', () async {
      final state = await prepareFirestoreReply();
      // The first request may be held elsewhere and commit after this
      // failure, so this marker keeps a second UI answer from allocating a
      // different Firestore document for the same parent question.
      state.writer.failure = StateError('permission-denied');
      await expectLater(
        state.worker.reply(state.payload, 'Mam'),
        throwsA(isA<StateError>()),
      );
      final operation = await state.db.metadata(
        'notificationReply:$scope:question',
      );
      expect(operation?['id'], state.writer.sent.single['messageId']);
      state.writer.failure = null;
      expect(await state.worker.reply(state.payload, 'Kupię'), false);
      expect(state.writer.sent, hasLength(1));
      expect(
        (await state.db.metadata('notificationReply:$scope:question'))?['id'],
        operation?['id'],
      );
    });

    test(
      'a timeout keeps the same Firestore document ID on redelivery',
      () async {
        final state = await prepareFirestoreReply();
        state.writer.failure = TimeoutException('no server confirmation yet');
        expect(await state.worker.reply(state.payload, 'Mam'), true);
        final messageId = state.writer.sent.single['messageId'];
        expect(
          (await state.db.metadata('notificationReply:$scope:question'))?['id'],
          messageId,
        );
        state.writer.failure = null;
        expect(await state.worker.reply(state.payload, 'Mam'), false);
        expect(state.writer.sent, hasLength(1));
        expect(state.writer.sent.single['messageId'], messageId);
      },
    );

    test('an ambiguous timeout cannot create a second reply ID', () async {
      final state = await prepareFirestoreReply();
      state.writer.failure = TimeoutException('outcome is uncertain');
      expect(await state.worker.reply(state.payload, 'Mam'), true);
      final originalId = state.writer.sent.single['messageId'];
      state.writer.failure = null;
      expect(await state.worker.reply(state.payload, 'Kupię'), false);
      expect(state.writer.sent, hasLength(1));
      expect(state.writer.sent.single['messageId'], originalId);
    });
  });
}
