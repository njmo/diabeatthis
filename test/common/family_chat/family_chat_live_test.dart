import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/application/family_chat_runtime.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:diabeatthis/features/family_chat/presentation/family_chat_conversation.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/firestore_family_chat_test_adapter.dart';
import 'support/family_chat_test_api.dart';

class _ClearGate extends FamilyChatDatabase {
  _ClearGate() : super(NativeDatabase.memory());
  final entered = Completer<void>();
  final release = Completer<void>();
  bool held = false;
  @override
  Future<void> clearAccount(String uid, {bool preserveHistory = false}) async {
    if (held) {
      entered.complete();
      await release.future;
      held = false;
    }
    await super.clearAccount(uid, preserveHistory: preserveHistory);
  }
}

class _DraftGateDb extends FamilyChatDatabase {
  _DraftGateDb() : super(NativeDatabase.memory());
  bool holdNextDraft = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> saveDraft(
    String scope,
    String target,
    String value, {
    int? serverNow,
    FamilyChatDraftEdit? edit,
    bool allowCreate = true,
  }) async {
    if (holdNextDraft) {
      holdNextDraft = false;
      entered.complete();
      await release.future;
    }
    await super.saveDraft(
      scope,
      target,
      value,
      serverNow: serverNow,
      edit: edit,
      allowCreate: allowCreate,
    );
  }
}

class _ShortcutReadGateDb extends FamilyChatDatabase {
  _ShortcutReadGateDb() : super(NativeDatabase.memory());
  bool hold = false;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Map<String, dynamic>?> metadata(String key) async {
    final value = await super.metadata(key);
    if (hold && key.startsWith('shortcutEdit:')) {
      hold = false;
      entered.complete();
      await release.future;
    }
    return value;
  }
}

/// Local Firestore SDK fake for tests that exercise the current typed chat
/// reader and writer contract. The legacy FamilyChatTestApi is kept for the
/// unrelated tests in this file.
class _LiveChatStore extends Fake implements FirebaseFirestore {
  final documents = <String, Map<String, dynamic>>{};
  int _autoId = 0;
  int _sequence = 0;
  int commitCount = 0;
  int batchCount = 0, writeCount = 0;
  int Function()? sequenceFloor;
  void Function(Map<String, dynamic>)? onMessage;
  Completer<void>? commitGate, commitEntered;
  int get now => DateTime.now().millisecondsSinceEpoch;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _LiveCollection(this, path);

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _LiveDocument(this, path);

  @override
  WriteBatch batch() {
    batchCount++;
    return _LiveBatch(this);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final transaction = _LiveTransaction(this);
    final result = await transactionHandler(transaction);
    transaction.commit();
    return result;
  }

  List<Map<String, dynamic>> get messageRows => [
    for (final entry in documents.entries)
      if (entry.key.contains('/chat/') && entry.key.contains('/messages/'))
        {...entry.value, 'id': entry.key.split('/').last},
  ];

  Future<void> _commit(
    List<({String path, Map<String, dynamic> data})> writes,
  ) async {
    commitCount++;
    _sequence = max(_sequence, sequenceFloor?.call() ?? 0);
    for (final write in writes) {
      final row = <String, dynamic>{
        ...write.data,
        'createdAt': now,
        'sentAt': now,
        'sequence': ++_sequence,
        'historyGeneration': 0,
        'policyRevision': 0,
        'expiresAt': now + 7 * 86400000,
      };
      if (write.path.contains('/messages/')) {
        row['id'] = write.path.split('/').last;
        final conversation = write.path.split('/')[3];
        row['conversationId'] = conversation;
        onMessage?.call(row);
      }
      documents[write.path] = row;
    }
    final gate = commitGate;
    if (gate != null) {
      commitGate = null;
      commitEntered?.complete();
      await gate.future;
    }
  }
}

class _LiveReads extends Fake implements FirestoreFamilyChatReads {
  _LiveReads(this.api, this.store);
  final FamilyChatTestApi api;
  final _LiveChatStore store;
  final unreadByTarget = <String, bool?>{};
  final pageRequests = <Map<String, Object?>>[];
  bool failShortcutFetch = false;
  Completer<void>? pageEntered, pageRelease;
  final shortcuts = <Map<String, dynamic>>[];

  void attach() {
    store.sequenceFloor = () => api.messages.fold<int>(
      0,
      (value, row) => max(value, row['sequence'] as int? ?? 0),
    );
    store.onMessage = (row) {
      final id = row['id'] as String;
      if (!api.messages.any((message) => message['id'] == id)) {
        api.messages.add(Map<String, dynamic>.of(row));
      }
    };
  }

  @override
  FirebaseFirestore get firestore => store;

  @override
  String? Function() get currentUid =>
      () => api.uid;

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async => {
    'uid': uid,
    'familyId': api.familyId,
    'epoch': api.epoch,
    'serverTime': store.now,
    'historyGeneration': 0,
    'account': {
      'enabled': api.accountEnabled,
      'revision': 0,
      'offGeneration': 0,
    },
    'policy': {
      'enabled': true,
      'revision': 0,
      'retention': 'week',
      'offGeneration': 0,
      'shortenings': [],
    },
    'members': [
      {
        'uid': uid,
        'role': api.caregiver ? 'managingCaregiver' : 'child',
        'displayName': api.caregiver ? 'Rodzic' : 'Dziecko',
        'epoch': api.epoch,
      },
      {
        'uid': 'mom',
        'role': api.caregiver ? 'child' : 'managingCaregiver',
        'displayName': api.caregiver ? 'Dziecko' : 'Opiekun',
        'epoch': 'p',
      },
      ...api.additionalMembers.map(
        (member) => {...member, 'epoch': member['epoch'] ?? 'd'},
      ),
    ],
  };

  List<Map<String, dynamic>> _rows(String target) {
    final byId = <String, Map<String, dynamic>>{};
    for (final row in api.messages) {
      final targetMatch = target == 'family'
          ? row['conversationId'] == 'family'
          : row['conversationId'] != 'family';
      if (targetMatch) byId[row['id'] as String] = Map<String, dynamic>.of(row);
    }
    for (final row in store.messageRows) {
      final targetMatch = target == 'family'
          ? row['conversationId'] == 'family'
          : row['targetUid'] == target || row['conversationId'] != 'family';
      if (targetMatch) byId[row['id'] as String] = row;
    }
    return byId.values.toList()..sort((a, b) {
      final bySequence = (a['sequence'] as int).compareTo(b['sequence'] as int);
      return bySequence != 0
          ? bySequence
          : (a['id'] as String).compareTo(b['id'] as String);
    });
  }

  @override
  Future<Map<String, dynamic>> fetchPage({
    required String uid,
    required Map<String, dynamic> config,
    required Map<String, Object?> request,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    pageRequests.add(Map<String, Object?>.of(request));
    final release = pageRelease;
    if (release != null) {
      pageRelease = null;
      pageEntered?.complete();
      await release.future;
    }
    final target = request['targetUid'] as String;
    var rows = _rows(target);
    final before = request['before'] as int?;
    final beforeId = request['beforeId'] as String?;
    final after = request['after'] as int?;
    final afterId = request['afterId'] as String?;
    if (before != null) {
      rows = rows.where((row) {
        final sequence = row['sequence'] as int;
        if (sequence != before) return sequence < before;
        return beforeId != null &&
            (row['id'] as String).compareTo(beforeId) < 0;
      }).toList();
    }
    if (after != null) {
      rows = rows.where((row) {
        final sequence = row['sequence'] as int;
        if (sequence != after) return sequence > after;
        return afterId == null || (row['id'] as String).compareTo(afterId) >= 0;
      }).toList();
    }
    final descending = after == null;
    final scanned = descending
        ? rows.reversed.take(50).toList()
        : rows.take(50).toList();
    final visible = [
      for (final row in scanned)
        if (FirestoreFamilyChatReads.matchesCurrentFamilyChatPeer(
          row,
          config,
          uid,
        ))
          row,
    ];
    final oldest = descending ? scanned.lastOrNull : scanned.firstOrNull;
    final newest = descending ? scanned.firstOrNull : scanned.lastOrNull;
    return {
      'messages': descending ? visible.reversed.toList() : visible,
      'cursor': newest?['sequence'] ?? after ?? 0,
      'cursorId': newest?['id'] ?? afterId,
      'oldestCursor': oldest?['sequence'] ?? 9007199254740991,
      'oldestCursorId': oldest?['id'],
      'hasMore': scanned.length == 50,
      'serverTime': serverNow,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'historyGeneration': config['historyGeneration'],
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
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final states = api.unreadByTarget ?? const <String, bool?>{};
    return {
      'conversations': [
        for (final entry in states.entries)
          {
            'id': entry.key,
            'targetUid': entry.key,
            'displayName': entry.key == 'family' ? 'Rodzina' : 'Opiekun',
            'active': true,
            'hasUnread': entry.value,
          },
      ].where((row) => (row['id'] as String).compareTo(after) > 0).toList(),
      'cursor': after,
      'hasMore': false,
      'serverTime': serverNow,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'historyGeneration': config['historyGeneration'],
    };
  }

  @override
  Future<Map<String, dynamic>> fetchMessageStates({
    required String uid,
    required String familyId,
    required List<String> ids,
    required Map policy,
    required String conversationId,
    Map<String, dynamic>? config,
    required Future<bool> Function() allowRequest,
  }) async => {
    'messages': [
      for (final row in [...api.messages, ...store.messageRows])
        if (ids.contains(row['id']) && row['conversationId'] == conversationId)
          Map<String, dynamic>.of(row),
    ],
    'serverTime': store.now,
  };

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async {
    if (failShortcutFetch) throw const CallableFailure('unavailable');
    return {'items': shortcuts, 'revision': 0, 'order': [], 'orderRevision': 0};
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
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _LiveCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _LiveCollection(this.store, this.path);
  final _LiveChatStore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _LiveDocument(store, '$path/${id ?? 'auto${++store._autoId}'}');
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _LiveCollection(store, '$this.path/$path');
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _LiveDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _LiveDocument(this.store, this.path);
  final _LiveChatStore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  FirebaseFirestore get firestore => store;
  @override
  CollectionReference<Map<String, dynamic>> get parent => _LiveCollection(
    store,
    path.split('/').take(path.split('/').length - 1).join('/'),
  );
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _LiveCollection(store, '$this.path/$path');
}

class _LiveBatch extends Fake implements WriteBatch {
  _LiveBatch(this.store);
  final _LiveChatStore store;
  final writes = <({String path, Map<String, dynamic> data})>[];
  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    store.writeCount++;
    writes.add((
      path: document.path,
      data: Map<String, dynamic>.from(data as Map),
    ));
  }

  @override
  Future<void> commit() async => store._commit(writes);
}

class _LiveTransaction extends Fake implements Transaction {
  _LiveTransaction(this.store);
  final _LiveChatStore store;
  final writes = <({String path, Map<Object, Object?> data, bool merge})>[];
  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> document,
  ) async => _LiveSnapshot<T>(store.documents[document.path] as T?);
  @override
  Transaction update(DocumentReference document, Map<Object, Object?> data) {
    writes.add((path: document.path, data: data, merge: true));
    return this;
  }

  @override
  Transaction set<T>(
    DocumentReference<T> document,
    T data, [
    SetOptions? options,
  ]) {
    writes.add((
      path: document.path,
      data: Map<Object, Object?>.from(data as Map),
      merge: options?.merge ?? false,
    ));
    return this;
  }

  void commit() {
    for (final write in writes) {
      final updates = write.data.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      store.documents[write.path] = {
        if (write.merge) ...?store.documents[write.path],
        ...updates,
      };
    }
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _LiveSnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _LiveSnapshot(this.value);
  final T? value;
  @override
  bool get exists => value != null;
  @override
  T? data() => value;
}

Future<void> _pumpSync(WidgetTester tester, FamilyChatSession session) async {
  var complete = false;
  final sync = session.synchronize()..then((_) => complete = true);
  for (var count = 0; count < 600 && !complete; count++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(complete, true);
  await sync;
}

Future<String> _seedUnknownLegacyOperation(
  FamilyChatDatabase db,
  String scope,
  int serverNow, {
  String text = 'Uncertain',
}) async {
  const id = 'legacy-unknown';
  await db.addTickets(scope, [
    {
      'id': id,
      'token': 'preserved-signed-ticket',
      'expiresAt': serverNow + 86400000,
    },
  ]);
  final queued = await db.enqueue(scope, 'mom', {
    'kind': 'text',
    'text': text,
    'answers': <String>[],
  }, serverNow);
  if (queued != id) throw StateError('Could not seed legacy operation');
  await db.failOperation(scope, id, 'expired');
  return id;
}

void main() {
  test(
    'conversation summaries reject foreign and stale responses, including after OFF',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)
        ..attach()
        ..unreadByTarget.addAll({'family': true, 'mom': false});
      final session = FamilyChatSession(
        uid: api.uid,
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      expect(session.hasUnreadIn('family'), isTrue);
      expect(session.hasUnreadIn('mom'), isFalse);
      reads.unreadByTarget['family'] = false;
      for (final override in [
        {'uid': 'other'},
        {'familyId': 'other'},
        {'epoch': 'old'},
        {'historyGeneration': -1},
        {'serverTime': 1},
      ]) {
        reads.conversationSummaryOverrides
          ..clear()
          ..addAll(override);
        await session.synchronize();
        expect(session.hasUnreadIn('family'), isTrue, reason: '$override');
      }
      reads.conversationSummaryOverrides.clear();
      await session.synchronize();
      expect(session.hasUnreadIn('family'), isFalse);

      final summaryEntered = Completer<void>();
      final summaryRelease = Completer<void>();
      final scope = session.scope!;
      reads
        ..conversationSummaryEntered = summaryEntered
        ..conversationSummaryRelease = summaryRelease;
      reads.unreadByTarget['family'] = true;
      final sync = session.synchronize();
      await summaryEntered.future;
      session.suspendIdentity();
      summaryRelease.complete();
      await sync;
      expect(session.hasUnreadIn('family'), isNull);
      api.accountEnabled = false;
      await db.fence.revokeAccount('child');
      await db.clearAccount('child');
      await session.synchronize();
      expect(session.hasUnreadIn('family'), isNull);
      expect(await db.metadata('threads:$scope'), isNull);
      expect(await db.messages(scope, 'family'), isEmpty);
    },
  );

  for (final networkChanged in [true, false]) {
    test(
      'Home reconnect resumes an SDK migration from the saved outbox: networkChanged=$networkChanged',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final api = FamilyChatTestApi('parent', caregiver: true);
        final store = FamilyChatTestFirestoreStore();
        final reads = FamilyChatTestFirestoreReads(api, store)..attach();
        final seed = FamilyChatSession(
          uid: 'parent',
          db: db,
          isCurrentAccount: () => true,
          chatReader: reads,
        );
        await seed.start();
        seed.dispose();
        reads.failConfiguration = true;
        final runtime = FamilyChatRuntime(db, chatReader: reads);
        addTearDown(runtime.dispose);
        await runtime.update('parent', true);
        final session = runtime.session!;
        expect(session.serverVerified, false);

        final scope = session.scope!;
        final tokenPayload = base64Url
            .encode(
              utf8.encode(
                jsonEncode({
                  'uid': 'parent',
                  'fid': api.familyId,
                  'epoch': api.epoch,
                  'version': 0,
                  'policyVersion': 0,
                }),
              ),
            )
            .replaceAll('=', '');
        await db.addTickets(scope, [
          {
            'id': 'reconnect-message',
            'token': '$tokenPayload.test-signature',
            'expiresAt':
                session.serverNow + const Duration(days: 1).inMilliseconds,
          },
        ]);
        expect(
          await db.enqueue(scope, 'mom', {
            'kind': 'text',
            'text': 'Reconnect from Home',
            'answers': <String>[],
            'replyTo': null,
          }, session.serverNow),
          'reconnect-message',
        );
        expect(store.messageRows, isEmpty);
        reads.failConfiguration = false;
        if (networkChanged) {
          runtime.setNetworkConnected(true);
        } else {
          runtime.setBackendVerified(true);
        }
        for (
          var attempt = 0;
          attempt < 10 && store.messageRows.isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(Duration.zero);
          await session.synchronize();
        }
        expect(store.messageRows, hasLength(1));
        expect(store.messageRows.single['text'], 'Reconnect from Home');
        expect(store.messageRows.single['kind'], 'text');
        expect(api.sendRequests, 0);
        expect(await db.outbox(scope), isEmpty);
      },
    );
  }
  test(
    'saved text, question and answer outbox entries migrate through the SDK writer',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      final scope = session.scope!;
      final expiresAt =
          session.serverNow + const Duration(days: 1).inMilliseconds;
      for (final (id, kind, text, answers, replyTo) in [
        ('legacy-text', 'text', 'Queued text', <String>[], null),
        ('legacy-question', 'question', 'Queued question', ['Yes', 'No'], null),
        ('legacy-answer', 'answer', 'Yes', <String>[], 'legacy-question'),
      ]) {
        final ticketPayload = base64Url
            .encode(
              utf8.encode(
                jsonEncode({
                  'uid': 'child',
                  'fid': api.familyId,
                  'epoch': api.epoch,
                  'version': 0,
                  'policyVersion': 0,
                }),
              ),
            )
            .replaceAll('=', '');
        await db.addTickets(scope, [
          {
            'id': id,
            'token': '$ticketPayload.test-signature',
            'expiresAt': expiresAt,
          },
        ]);
        final queued = await db.enqueue(scope, 'mom', {
          'kind': kind,
          'text': text,
          'answers': answers,
          'replyTo': replyTo,
        }, session.serverNow);
        expect(queued, id);
      }
      expect(await db.outbox(scope), hasLength(3));
      expect(store.messageRows, isEmpty);
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      await session.synchronize();
      expect(api.sendRequests, 0);
      expect(store.messageRows, hasLength(3));
      expect(store.messageRows.map((row) => row['kind']).toSet(), {
        'text',
        'question',
        'answer',
      });
      expect(store.messageRows.map((row) => row['text']).toSet(), {
        'Queued text',
        'Queued question',
        'Yes',
      });
      expect(await db.outbox(scope), isEmpty);
    },
  );
  testWidgets(
    'answer card is read only when its own text enters the viewport',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('parent', caregiver: true);
      api.additionalMembers.add({
        'uid': 'dad',
        'role': 'managingCaregiver',
        'displayName': 'Tata',
      });
      final now = DateTime.now().millisecondsSinceEpoch;
      api.messages.addAll([
        {
          'id': 'long-question',
          'kind': 'question',
          'conversationId': 'family',
          'participants': {'parent': api.epoch, 'mom': 'p'},
          'text': List.filled(60, 'Długie pytanie').join('\n'),
          'senderUid': 'mom',
          'answers': ['Tak'],
          'sequence': 1,
          'sentAt': now,
          'expiresAt': now + 86400000,
          'receipts': {
            'parent': {'deliveredAt': null, 'readAt': null},
          },
        },
        {
          'id': 'inline-answer',
          'kind': 'answer',
          'conversationId': 'family',
          'participants': {'parent': api.epoch, 'mom': 'p'},
          'replyTo': 'long-question',
          'text': 'Tak',
          'senderUid': 'dad',
          'answers': <String>[],
          'sequence': 2,
          'sentAt': now + 1,
          'expiresAt': now + 86400000,
          'receipts': {
            'parent': {'deliveredAt': null, 'readAt': null},
          },
        },
      ]);
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'parent',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      Widget app() => MaterialApp(
        locale: const Locale('pl'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ListenableBuilder(
          listenable: session,
          builder: (_, _) => FamilyChatConversation(
            isCaregiver: true,
            session: session,
            initialTarget: 'family',
          ),
        ),
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final list = tester.widget<ListView>(find.byType(ListView));
      list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await _pumpSync(tester, session);
      final scope = session.scope!;
      expect(await db.locallyRead(scope, 'long-question'), isTrue);
      expect(await db.locallyRead(scope, 'inline-answer'), isFalse);
      list.controller!.jumpTo(list.controller!.position.minScrollExtent);
      await tester.pumpAndSettle();
      await _pumpSync(tester, session);
      expect(await db.locallyRead(scope, 'inline-answer'), isTrue);
      expect(find.text('Tata'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
    },
  );
  for (final caregiver in [false, true]) {
    testWidgets(
      'question and selected answer use separate marked cards: caregiver=$caregiver',
      (tester) async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        final uid = caregiver ? 'parent' : 'child';
        final api = FamilyChatTestApi(uid, caregiver: caregiver);
        final now = DateTime.now().millisecondsSinceEpoch;
        api.messages.addAll([
          {
            'id': 'q',
            'conversationId': 'family',
            'kind': 'question',
            'text': 'Masz śniadanie?',
            'senderUid': caregiver ? uid : 'mom',
            'answers': ['Mam', 'Nie mam'],
            'sequence': 1,
            'sentAt': now,
            'expiresAt': now + 86400000,
            'receipts': <String, dynamic>{},
          },
          {
            'id': 'a',
            'conversationId': 'family',
            'answerIndex': 0,
            'kind': 'answer',
            'replyTo': 'q',
            'text': 'Mam',
            'senderUid': caregiver ? 'mom' : uid,
            'answers': <String>[],
            'sequence': 2,
            'sentAt': now + 1,
            'expiresAt': now + 86400000,
            'receipts': <String, dynamic>{},
          },
        ]);
        final session = FamilyChatSession(
          uid: uid,
          db: db,
          isCurrentAccount: () => true,
          chatReader: FamilyChatTestFirestoreReads(
            api,
            FamilyChatTestFirestoreStore(),
          )..attach(),
        );
        await session.start();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: FamilyChatConversation(
              isCaregiver: caregiver,
              session: session,
              initialTarget: 'family',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Masz śniadanie?'), findsOneWidget);
        expect(find.text('Mam'), findsOneWidget);
        expect(find.text('Nie mam'), findsNothing);
        expect(find.widgetWithText(OutlinedButton, 'Mam'), findsNothing);
        expect(find.text('Selected reply'), findsOneWidget);
        expect(find.byIcon(Icons.help_outline_rounded), findsWidgets);
        expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        session.dispose();
        await db.close();
      },
    );
  }
  testWidgets(
    'parent send arrow sends text directly and canceled question does not consume the draft',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'parent',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: true, session: session),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Zwykły tekst');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij pytanie'));
      await tester.pumpAndSettle();
      expect(api.sendRequests, 0);
      await tester.tap(find.byTooltip('Zamknij formularz'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Zwykły tekst',
      );
      await tester.tap(find.byTooltip('Wyślij wiadomość'));
      await tester.pumpAndSettle();
      expect(find.text('Zapytaj dziecko'), findsNothing);
      expect(store.messageRows.single['kind'], 'text');
      expect(store.messageRows.single['text'], 'Zwykły tekst');
      expect(store.messageRows.single['answers'], isEmpty);
      expect(api.sendRequests, 0);
      expect(await db.outbox(session.scope!), isEmpty);
      expect(await db.draft(session.scope!, 'mom'), '');
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'parent question button opens the spaced form and sends exactly one chosen reply',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('parent', caregiver: true);
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'parent',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: true, session: session),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Masz wodę?');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij pytanie'));
      await tester.pumpAndSettle();
      final question = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Treść pytania',
      );
      expect(
        tester.getTopLeft(question).dy -
            tester
                .getBottomLeft(
                  find.text('Dodaj pytanie i opcjonalne odpowiedzi.'),
                )
                .dy,
        greaterThanOrEqualTo(12),
      );
      expect(api.sendRequests, 0);
      await tester.tap(find.byTooltip('Dodaj odpowiedź'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == 'Odpowiedź 1',
        ),
        'Tak',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Wyślij pytanie'));
      await tester.pumpAndSettle();
      expect(store.messageRows.single['kind'], 'question');
      expect(store.messageRows.single['text'], 'Masz wodę?');
      expect(store.messageRows.single['answers'], ['Tak']);
      expect(api.sendRequests, 0);
      expect(await db.outbox(session.scope!), isEmpty);
      expect(await db.draft(session.scope!, 'mom'), '');
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'expired open composer clears and closing cannot restore its old body',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ListenableBuilder(
            listenable: session,
            builder: (context, _) =>
                FamilyChatConversation(isCaregiver: false, session: session),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Private draft');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final target = session.targets.firstWhere(
        (target) => session.draft(target).isNotEmpty,
      );
      expect(await db.draft(session.scope!, target), 'Private draft');
      await db.purge(session.scope!, session.serverNow + 8 * 86400000);
      await session.synchronize();
      await tester.pumpAndSettle();
      expect(find.text('Private draft'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(await db.draft(session.scope!, target), '');
      session.dispose();
      await db.close();
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'redacted unknown status survives real SQLite reopen without retaining its body or retrying a send',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'chat-outcome-restart-',
      );
      final file = File('${directory.path}/chat.sqlite');
      var db = FamilyChatDatabase(NativeDatabase(file));
      FamilyChatSession? session;
      addTearDown(() async {
        session?.dispose();
        await db.close();
        await directory.delete(recursive: true);
      });
      const scope = '["child","f","e"]';
      await db.addTickets(scope, [
        {'id': 'old-operation', 'token': 'old-ticket', 'expiresAt': 100},
      ]);
      await db.enqueue(scope, 'mom', {
        'text': 'PRIVATE ORIGINAL BODY',
        'kind': 'text',
      }, 10);
      await db.failOperation(
        scope,
        'old-operation',
        'expired',
      ); // Legacy database.
      await db.purge(scope, 604800101);
      await db.close();
      db = FamilyChatDatabase(NativeDatabase(file));
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final current = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      session = current;
      await current.start();
      expect(current.messages('mom').single['redactedOutcome'], true);
      expect(
        current.messages('mom').single['text'],
        isNot(contains('PRIVATE ORIGINAL BODY')),
      );
      final stateReadsBefore = reads.messageStatesRequests;
      await current.verifyOutcome('mom', 'old-operation');
      expect(reads.messageStatesRequests, greaterThan(stateReadsBefore));
      expect(store.messageRows, isEmpty);
      expect(api.sendRequests, 0);
      expect(
        (await current.db.metadata(
          'outcome:["child","f","e"]:old-operation',
        ))?['state'],
        'unknown',
      );
      await current.discardOutcome('mom', 'old-operation');
      expect(current.messages('mom'), isEmpty);
      expect(
        await current.db.metadata('outcome:["child","f","e"]:old-operation'),
        isNull,
      );
      await current.synchronize();
    },
  );
  testWidgets(
    'redacted unknown marker offers read-only status verification and local discard without resend',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      const scope = '["child","f","e"]';
      await db.setMetadata('outcome:$scope:old-operation', {
        'id': 'old-operation',
        'state': 'unknown',
        'target': 'mom',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final current = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await current.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ListenableBuilder(
            listenable: current,
            builder: (context, _) => FamilyChatConversation(
              isCaregiver: false,
              session: current,
              initialTarget: 'mom',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Treść wiadomości została usunięta z tego urządzenia.'),
        findsOneWidget,
      );
      expect(find.text('Sprawdź status'), findsOneWidget);
      expect(find.text('Ponów wysyłanie'), findsNothing);
      final stateReadsBefore = reads.messageStatesRequests;
      await tester.tap(find.text('Sprawdź status'));
      await _pumpSync(tester, current);
      await tester.pumpAndSettle();
      expect(reads.messageStatesRequests, greaterThan(stateReadsBefore));
      expect(
        find.text('Treść wiadomości została usunięta z tego urządzenia.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Usuń lokalny status'));
      await _pumpSync(tester, current);
      await tester.pumpAndSettle();
      expect(
        find.text('Treść wiadomości została usunięta z tego urządzenia.'),
        findsNothing,
      );
      expect(api.sendRequests, 0);
      expect(store.messageRows, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await current.synchronize();
      current.dispose();
      await db.close();
    },
  );
  test(
    'a preserved unknown send does not block a new SDK message or verification',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      final scope = session.scope!;
      final oldOperation = await _seedUnknownLegacyOperation(
        db,
        scope,
        session.serverNow,
      );
      await session.synchronize();
      expect(session.enabled, true);
      final uncertain = session
          .messages('mom')
          .singleWhere((message) => message['id'] == oldOperation);
      expect(uncertain['sendOutcomeUnknown'], true);

      final stateReadsBefore = reads.messageStatesRequests;
      await session.send('mom', 'A different message');
      await Future<void>.delayed(Duration.zero);
      await session.synchronize();
      expect(store.messageRows.map((row) => row['text']), [
        'A different message',
      ]);
      await expectLater(session.retry('mom', oldOperation), throwsStateError);
      await session.verifyOutcome('mom', oldOperation);
      expect(reads.messageStatesRequests, greaterThan(stateReadsBefore));
      expect(api.sendRequests, 0);
      expect(store.messageRows, hasLength(1));
      expect(await db.outbox(scope), hasLength(1));
      expect(
        session
            .messages('mom')
            .where((message) => message['sendOutcomeUnknown'] == true),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'a preserved unknown delivery offers SDK verification instead of resend',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      final scope = session.scope!;
      await _seedUnknownLegacyOperation(db, scope, session.serverNow);
      await session.synchronize();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(
            isCaregiver: false,
            session: session,
            initialTarget: 'mom',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nie udało się potwierdzić wysłania.'), findsOneWidget);
      expect(find.text('Sprawdź status'), findsOneWidget);
      expect(find.text('Ponów wysyłanie'), findsNothing);
      final stateReadsBefore = reads.messageStatesRequests;
      await tester.tap(find.text('Sprawdź status'));
      await _pumpSync(tester, session);
      await tester.pumpAndSettle();
      expect(reads.messageStatesRequests, greaterThan(stateReadsBefore));
      expect(find.text('Nie udało się potwierdzić wysłania.'), findsOneWidget);
      expect(await db.outbox(scope), hasLength(1));
      expect(store.messageRows, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      session.dispose();
      await db.close();
    },
  );
  // The retired reserveFamilyChatOperations ticket call and
  // sendFamilyChatMessage callable have no direct current SDK read operation.
  // SDK outgoing writes are fenced by the writer tests below; these late-read
  // checks cover current Firestore reads instead.
  for (final operation in [
    'fetchConversations',
    'fetchPage',
    'fetchMessageStates',
    'fetchShortcuts',
    'loadHistory',
  ]) {
    test(
      'late $operation response cannot recreate cache after completed OFF purge',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final api = FamilyChatTestApi('child');
        final store = FamilyChatTestFirestoreStore();
        final reads = FamilyChatTestFirestoreReads(api, store)..attach();
        final session = FamilyChatSession(
          uid: 'child',
          db: db,
          isCurrentAccount: () => true,
          chatReader: reads,
        );
        addTearDown(session.dispose);
        await session.start();
        final scope = session.scope!;
        final entered = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        late Future<void> pending;
        switch (operation) {
          case 'fetchConversations':
            reads
              ..conversationsEntered = entered
              ..conversationsRelease = release;
            pending = session.synchronize();
          case 'fetchPage':
          case 'loadHistory':
            reads
              ..pageEntered = entered
              ..pageRelease = release;
            // History refresh may return normally after a stale response is
            // discarded; the privacy contract is that it cannot restore cache.
            pending = session.loadHistory('mom', latest: true);
          case 'fetchMessageStates':
            reads
              ..messageStatesEntered = entered
              ..messageStatesRelease = release;
            await db.setMetadata('outcome:$scope:off-test', {'target': 'mom'});
            pending = session
                .verifyOutcome('mom', 'off-test')
                .then<void>(
                  (_) =>
                      fail('held message-state read must be refused after OFF'),
                  onError: (Object error) => expect(
                    error,
                    isA<CallableFailure>().having(
                      (failure) => failure.code,
                      'code',
                      'cancelled',
                    ),
                  ),
                );
          case 'fetchShortcuts':
            reads
              ..shortcutFetchEntered = entered
              ..shortcutFetchGate = release;
            pending = session.synchronize();
        }
        await entered.future.timeout(const Duration(seconds: 3));
        await db.fence.revokeAccount('child');
        await db.clearAccount('child');
        release.complete();
        await pending;
        expect(await db.messages(scope, 'mom'), isEmpty);
        expect(await db.receipts(scope), isEmpty);
        expect(await db.outbox(scope), isEmpty);
        expect(
          await db.validTicketCount(
            scope,
            DateTime.now().millisecondsSinceEpoch,
          ),
          0,
        );
        for (final key in [
          'threads:$scope',
          'cursor:$scope:mom',
          'shortcuts:$scope',
          'account:child',
        ]) {
          expect(await db.metadata(key), isNull, reason: key);
        }
      },
    );
  }
  test(
    'cold cached history cannot use stored tickets or write receipts and shortcuts',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      FamilyChatSession create() => FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      final first = create();
      await first.start();
      expect(first.serverVerified, true);
      final scope = first.scope!;
      await db.addTickets(scope, [
        {
          'id': 'cached-ticket',
          'token': 'legacy-ticket-must-not-be-used',
          'expiresAt': first.serverNow + 86400000,
        },
      ]);
      first.dispose();
      reads.failConfiguration = true;
      await db.fence.block();
      final cached = create();
      addTearDown(cached.dispose);
      await cached.start();
      expect(cached.enabled, true);
      expect(cached.serverVerified, false);
      await cached.saveDraft('mom', 'Private offline draft');
      expect(await db.draft(scope, 'mom'), 'Private offline draft');
      final before = (await db.outbox(scope)).length;
      await cached.send('mom', 'Queued offline');
      await cached.send('mom', 'Answer', kind: 'answer', replyTo: 'question');
      await Future<void>.delayed(Duration.zero);
      expect((await db.outbox(scope)).length, before);
      expect(
        cached
            .messages('mom')
            .where((message) => message['delivery'] == 'pending')
            .length,
        2,
      );
      expect(store.messageRows, hasLength(2));
      expect(
        await db.validTicketCount(scope, cached.serverNow),
        1,
        reason: 'cached SDK sends must not consume legacy tickets',
      );
      await expectLater(
        cached.saveShortcuts([
          {'id': 'a', 'text': 'No'},
        ]),
        throwsStateError,
      );
      expect(await cached.markRead('mom'), false);
      await cached.retry('mom', 'pending');
      expect((await db.outbox(scope)).length, before);
      expect(await db.metadata('shortcutEdit:$scope'), isNull);
      expect(api.sendRequests, 0);
      reads.failConfiguration = false;
      await cached.synchronize();
      expect(cached.serverVerified, true);
      cached.suspendIdentity();
      expect(cached.serverVerified, false);
      await expectLater(cached.send('mom', 'Suspended'), throwsStateError);
    },
  );

  test(
    'independent OFF blocks an otherwise verified session before enqueue',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      expect(session.serverVerified, true);
      final scope = session.scope!;
      await db.fence.revokeAccount('child');
      await db.clearAccount('child');
      await expectLater(session.send('mom', 'Blocked'), throwsStateError);
      await expectLater(session.saveShortcuts([]), throwsStateError);
      expect(await session.markRead('mom'), false);
      await session.saveDraft('mom', 'Must not recreate after OFF');
      expect(await db.draft(scope, 'mom'), '');
      expect(await db.outbox(scope), isEmpty);
      expect(store.messageRows, isEmpty);
    },
  );
  // The retired lowTreatment chat-card matrix is covered by current contracts:
  // active/expired/amount/retry/restored-amount/stale-scope UI lives in
  // treatment_acceptance_sheet_test.dart; recorded/awaiting-ACK/completed-
  // elsewhere/unavailable outcomes live in family_chat_consumption_action_test
  // and family_chat_presenter_provider_test; durable save/recovery lives in
  // confirm_family_treatment_test; ordinary question/answer remains covered by
  // family_chat_conversation_test. Old lowTreatment chat-card buttons no longer
  // exist; push opens the FamilyRequest sheet and supplies these statuses.
  test('cache reload is serialized with a newer local shortcut edit', () async {
    final db = _ShortcutReadGateDb();
    addTearDown(db.close);
    final api = FamilyChatTestApi('child');
    final reads = FamilyChatTestFirestoreReads(
      api,
      FamilyChatTestFirestoreStore(),
    )..attach();
    final session = FamilyChatSession(
      uid: 'child',
      db: db,
      isCurrentAccount: () => true,
      chatReader: reads,
    );
    addTearDown(session.dispose);
    await session.start();
    final item = {
      'id': 'one',
      'label': 'OK',
      'text': 'Original',
      'answers': <String>[],
      'emoji': '👍',
    };
    await session.saveShortcuts([item]);
    await session.synchronize();
    db.hold = true;
    final sync = session.synchronize();
    await db.entered.future;
    final save = session.saveShortcuts([
      {...item, 'text': 'New local edit'},
    ]);
    db.release.complete();
    await save;
    await sync;
    await session.synchronize();
    expect(session.shortcuts!.single['text'], 'New local edit');
    expect(
      (api.shortcutState['items'] as List).single['text'],
      'New local edit',
    );
  });
  test(
    'a newer offline edit survives restart after an older own commit loses its response',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      FamilyChatSession create() => FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      final first = create();
      await first.start();
      final response = Completer<void>();
      api.shortcutResponseGate = response;
      api.shortcutCommitEntered = Completer<void>();
      final item = {
        'id': 'one',
        'label': 'OK',
        'text': 'First',
        'answers': <String>[],
        'emoji': '👍',
      };
      await first.saveShortcuts([item]);
      await api.shortcutCommitEntered!.future;
      await first.saveShortcuts([
        {...item, 'text': 'Newer offline edit'},
      ]);
      first.dispose();
      await first.synchronize();
      final second = create();
      addTearDown(second.dispose);
      await second.start();
      expect(second.shortcutConflict, false);
      expect(second.shortcutPending, false);
      expect(
        (api.shortcutState['items'] as List).single['text'],
        'Newer offline edit',
      );
      expect(api.shortcutState['revision'], 2);
      response.complete();
    },
  );
  test(
    'offline shortcut edits survive a session restart and resolve a real revision conflict explicitly',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      FamilyChatSession create() => FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      final first = create();
      await first.start();
      final item = {
        'id': 'one',
        'label': 'OK',
        'text': 'Original',
        'answers': <String>[],
        'emoji': '👍',
      };
      await first.saveShortcuts([item]);
      await first.synchronize();
      api.failShortcutFetch = true;
      await first.saveShortcuts([
        {...item, 'text': 'My offline edit'},
      ]);
      await first.synchronize();
      expect(first.shortcutPending, true);
      first.dispose();
      api.shortcutState = {
        ...api.shortcutState,
        'revision': 2,
        'items': [
          {...item, 'text': 'Other device edit'},
        ],
      };
      api.failShortcutFetch = false;
      final second = create();
      addTearDown(second.dispose);
      await second.start();
      expect(second.shortcutConflict, true);
      expect(second.shortcuts!.single['text'], 'My offline edit');
      expect(
        (api.shortcutState['items'] as List).single['text'],
        'Other device edit',
      );
      await second.resolveShortcutConflict(keepMine: true);
      await second.synchronize();
      expect(second.shortcutPending, false);
      expect(
        (api.shortcutState['items'] as List).single['text'],
        'My offline edit',
      );
      api.failShortcutFetch = true;
      await second.saveShortcuts([
        {...item, 'text': 'Discard me'},
      ]);
      await second.synchronize();
      api.shortcutState = {
        ...api.shortcutState,
        'revision': 4,
        'items': [
          {...item, 'text': 'Keep server'},
        ],
      };
      api.failShortcutFetch = false;
      await second.synchronize();
      expect(second.shortcutConflict, true);
      await second.resolveShortcutConflict(keepMine: false);
      expect(second.shortcuts!.single['text'], 'Keep server');
      await second.synchronize();
    },
  );
  test(
    'lost shortcut save response reconciles matching contents without another revision',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      api.failAfterShortcutCommit = true;
      await session.saveShortcuts([
        {
          'id': 'one',
          'label': 'OK',
          'text': 'Full text',
          'answers': <String>[],
          'emoji': '👍',
        },
      ]);
      await session.synchronize();
      await session.synchronize();
      expect(api.shortcutState['revision'], 1);
      expect(session.shortcutPending, false);
    },
  );
  for (final ordering in [false, true]) {
    test(
      'stalled shortcut mutation cannot block later message: order=$ordering',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final api = FamilyChatTestApi('child');
        final store = FamilyChatTestFirestoreStore();
        final reads = FamilyChatTestFirestoreReads(api, store)..attach();
        final session = FamilyChatSession(
          uid: 'child',
          db: db,
          isCurrentAccount: () => true,
          chatReader: reads,
        );
        addTearDown(session.dispose);
        await session.start();
        final item = {
          'id': 'one',
          'label': 'OK',
          'text': 'OK',
          'answers': <String>[],
          'emoji': '👍',
        };
        await session.saveShortcuts([item]);
        await session.synchronize();
        final gate = Completer<void>();
        if (ordering) {
          api.shortcutOrderGate = gate;
        } else {
          api.shortcutSaveGate = gate;
        }
        await session.saveShortcuts([item], orderOnly: ordering);
        await session.send('mom', 'Independent message');
        await session.synchronize().timeout(const Duration(seconds: 6));
        expect(api.messages.single['text'], 'Independent message');
        expect(store.messageRows.single['text'], 'Independent message');
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        await session.synchronize();
      },
    );
  }
  test(
    'a stalled shortcut request times out and cannot hold later sends indefinitely',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      api.shortcutFetchGate = Completer<void>();
      api.shortcutFetchEntered = Completer<void>();
      final syncing = session.synchronize();
      await api.shortcutFetchEntered!.future;
      await session.send('mom', 'Queued after shortcut stalled');
      await syncing.timeout(const Duration(seconds: 6));
      expect(api.messages.single['text'], 'Queued after shortcut stalled');
      api.shortcutFetchGate!.complete();
      await session.synchronize();
    },
  );
  testWidgets(
    'a long child reply keeps full text and a valid short wheel label',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      await tester.tap(find.byTooltip('Szybka odpowiedź'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dodaj odpowiedź'));
      await tester.pumpAndSettle();
      const text =
          'Odpiszę po lekcji, teraz nie mogę rozmawiać ale wszystko jest dobrze';
      await tester.enterText(
        find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == 'Treść odpowiedzi',
        ),
        text,
      );
      await tester.tap(find.text('Zapisz odpowiedź'));
      await tester.pumpAndSettle();
      await _pumpSync(tester, session);
      final item = (api.shortcutState['items'] as List).last as Map;
      expect(item['text'], text);
      expect((item['label'] as String).length, 40);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'offline wheel deletion keeps visible labels aligned with the selected reply',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      await tester.tap(find.byTooltip('Szybka odpowiedź'));
      await tester.pumpAndSettle();
      api.failShortcutSave = true;
      api.shortcutSaveGate = Completer<void>();
      await tester.longPress(find.text('Już patrzę'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Usuń skrót'));
      await tester.pump(const Duration(milliseconds: 50));
      api.shortcutSaveGate!.complete();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(find.text('Już patrzę'), findsNothing);
      await tester.tap(find.text('Odpiszę na przerwie'));
      await tester.pumpAndSettle();
      await _pumpSync(tester, session);
      expect(store.messageRows.single['text'], 'Odpiszę na przerwie');
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
    },
  );
  test(
    'shortcut endpoint failure does not prevent outgoing messages',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = _LiveReads(api, _LiveChatStore())..failShortcutFetch = true;
      reads.attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      await session.send('mom', 'Still delivered');
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(session.messages('mom').map((row) => row['text']), [
        'Still delivered',
      ]);
      expect(reads.store.messageRows, hasLength(1));
      expect(session.error, isNull);
      expect(await db.outbox(session.scope!), isEmpty);
    },
  );
  test(
    'history confirms a committed outgoing message without a watch duplicate',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = _LiveReads(api, _LiveChatStore())..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      await session.send('mom', 'Confirmed through history');
      await Future<void>.delayed(Duration.zero);

      expect(reads.store.messageRows, hasLength(1));
      expect(
        reads.store.messageRows.single['text'],
        'Confirmed through history',
      );
      await session.loadHistory('mom', latest: true);

      final visible = session
          .messages('mom')
          .where((row) => row['text'] == 'Confirmed through history')
          .toList();
      expect(visible, hasLength(1));
      expect(visible.single['delivery'], isNot('pending'));
      expect(await db.outbox(session.scope!), isEmpty);
    },
  );
  test(
    'shortcut CRUD and private order survive reopening and offline edits remain durable',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      FamilyChatSession create() => FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      final first = create();
      await first.start();
      final a = {
        'id': 'one',
        'label': 'Przerwa',
        'text': 'Odpiszę na przerwie',
        'answers': <String>[],
        'emoji': '⏰',
      };
      final b = {
        'id': 'two',
        'label': 'OK',
        'text': 'Wszystko dobrze',
        'answers': <String>[],
        'emoji': '👍',
      };
      await first.saveShortcuts([a, b]);
      await first.saveShortcuts([b, a], orderOnly: true);
      await first.synchronize();
      first.dispose();
      final second = create();
      addTearDown(second.dispose);
      await second.start();
      expect(second.shortcuts!.map((item) => item['id']), ['two', 'one']);
      await second.saveShortcuts([
        b,
        {...a, 'label': 'Później', 'emoji': '👀'},
      ]);
      expect(second.shortcuts!.last['emoji'], '👀');
      await second.synchronize();
      api.failShortcutSave = true;
      await second.saveShortcuts([]);
      await second.synchronize();
      expect(second.shortcuts!, isEmpty);
      expect(second.shortcutPending, isTrue);
      api.failShortcutSave = false;
      await second.saveShortcuts([b]);
      await second.synchronize();
      expect(second.shortcuts!.single['id'], 'two');
      await second.invalidate();
      expect(await db.metadata('shortcuts:["child","f","e"]'), isNull);
      expect(await db.metadata('shortcutEdit:["child","f","e"]'), isNull);
    },
  );
  test(
    'large history stays bounded, older page survives sync and unread spans cached pages',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var index = 1; index <= 125; index++) {
        api.messages.add({
          'id': 'message$index',
          'conversationId': 'mom',
          'targetUid': 'mom',
          'participants': {'child': 'e', 'mom': 'p'},
          'senderUid': 'mom',
          'sequence': index,
          'sentAt': now + index,
          'expiresAt': now + 86400000,
          'text': 'Question $index',
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        });
      }
      final reads = _LiveReads(api, _LiveChatStore())..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      expect(session.messages('mom').length, 50);
      expect(session.messages('mom').first['sequence'], 76);
      expect(session.unreadCount, 50);
      await session.loadHistory('mom');
      await session.synchronize();
      expect(session.messages('mom').length, 50);
      expect(session.messages('mom').first['sequence'], 26);
      expect(session.unreadCount, 100);
      await session.markRead('mom', ids: {'message26'});
      expect(session.unreadCount, 99);
      await session.loadHistory('mom', latest: true);
      expect(session.messages('mom').first['sequence'], 76);
      expect(session.unreadCount, 99);
      await session.synchronize();
      for (var index = 126; index <= 175; index++) {
        api.messages.add({
          'id': 'message$index',
          'conversationId': 'mom',
          'targetUid': 'mom',
          'participants': {'child': 'e', 'mom': 'p'},
          'senderUid': 'mom',
          'sequence': index,
          'sentAt': now + index,
          'expiresAt': now + 86400000,
          'text': 'New',
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        });
      }
      await session.synchronize();
      expect(session.messages('mom').first['sequence'], 126);
      await session.loadHistory('mom');
      expect(session.messages('mom').first['sequence'], 76);
      await session.send('mom', 'Back to latest');
      await session.synchronize();
      expect(session.messages('mom').first['sequence'], 127);
      await session.loadHistory('mom');
      expect(session.messages('mom').first['sequence'], 77);
      await session.synchronize();
    },
  );
  test('older history advances past a fully filtered index page', () async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final api = FamilyChatTestApi('child');
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var index = 1; index <= 125; index++) {
      api.messages.add({
        'id': 'message$index',
        'conversationId': 'mom',
        'targetUid': 'mom',
        'participants': {
          'child': index >= 26 && index <= 75 ? 'old-child-epoch' : 'e',
          'mom': 'p',
        },
        'senderUid': 'mom',
        'sequence': index,
        'sentAt': now,
        'expiresAt': now + 86400000,
        'text': 'Question',
        'hidden': index >= 26 && index <= 75,
        'receipts': {
          'child': {'deliveredAt': null, 'readAt': null},
        },
      });
    }
    final reads = _LiveReads(api, _LiveChatStore())..attach();
    final session = FamilyChatSession(
      uid: 'child',
      db: db,
      isCurrentAccount: () => true,
      chatReader: reads,
    );
    addTearDown(session.dispose);
    await session.start();
    expect(session.messages('mom').first['sequence'], 76);
    await session.loadHistory('mom');
    await session.loadHistory('mom');
    expect(session.messages('mom').first['sequence'], 1);
    expect(session.messages('mom').last['sequence'], 25);
    await session.synchronize();
  });
  test(
    'older history starts before the raw boundary of the latest page',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var index = 1; index <= 125; index++) {
        api.messages.add({
          'id': 'message$index',
          'conversationId': 'mom',
          'targetUid': 'mom',
          'participants': {
            'child': index >= 76 && index <= 99 ? 'old-child-epoch' : 'e',
            'mom': 'p',
          },
          'senderUid': 'mom',
          'sequence': index,
          'sentAt': now,
          'expiresAt': now + 86400000,
          'text': 'Question $index',
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        });
      }
      final reads = _LiveReads(api, _LiveChatStore())..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      expect(session.messages('mom').length, 26);
      expect(session.messages('mom').first['sequence'], 100);
      expect(session.messages('mom').last['sequence'], 125);
      expect(reads.pageRequests.first['latest'], true);

      await session.loadHistory('mom');

      final olderRequest = reads.pageRequests.last;
      expect(olderRequest['targetUid'], 'mom');
      expect(olderRequest['before'], 76);
      expect(olderRequest['beforeId'], 'message76');
      expect(session.messages('mom').first['sequence'], 26);
      expect(session.messages('mom').last['sequence'], 75);
      expect(
        session.messages('mom').every((message) => message['sequence'] < 76),
        isTrue,
      );
    },
  );
  test('history cursor breaks equal timestamp ties by document ID', () async {
    final api = FamilyChatTestApi('child');
    final now = DateTime.now().millisecondsSinceEpoch;
    Map<String, dynamic> row(String id) => {
      'id': id,
      'conversationId': 'mom',
      'targetUid': 'mom',
      'participants': {'child': 'e', 'mom': 'p'},
      'senderUid': 'mom',
      'sequence': 42,
      'sentAt': now,
      'expiresAt': now + 86400000,
      'text': id,
      'receipts': {
        'child': {'deliveredAt': null, 'readAt': null},
      },
    };
    for (var index = 0; index <= 50; index++) {
      api.messages.add(row('tie${index.toString().padLeft(2, '0')}'));
    }
    final reads = _LiveReads(api, _LiveChatStore())..attach();
    final config = await reads.fetchConfiguration('child');
    final allow = () async => true;
    final firstPage = await reads.fetchPage(
      uid: 'child',
      config: config,
      request: const {'targetUid': 'mom', 'latest': true},
      serverNow: now,
      allowRequest: allow,
    );
    expect(firstPage['messages'], hasLength(50));
    expect(firstPage['oldestCursor'], 42);
    expect(firstPage['oldestCursorId'], 'tie01');
    expect((firstPage['messages'] as List).first['id'], 'tie01');
    expect((firstPage['messages'] as List).last['id'], 'tie50');

    final nextPage = await reads.fetchPage(
      uid: 'child',
      config: config,
      request: const {'targetUid': 'mom', 'before': 42, 'beforeId': 'tie01'},
      serverNow: now,
      allowRequest: allow,
    );
    expect(nextPage['messages'], hasLength(1));
    expect((nextPage['messages'] as List).single['id'], 'tie00');
    expect(nextPage['oldestCursorId'], 'tie00');

    final db = FamilyChatDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final session = FamilyChatSession(
      uid: 'child',
      db: db,
      isCurrentAccount: () => true,
      chatReader: reads,
    );
    addTearDown(session.dispose);
    await session.start();
    expect(session.messages('mom').length, 50);
    expect(session.messages('mom').first['id'], 'tie01');
    expect(session.messages('mom').last['id'], 'tie50');

    api.messages.add(row('tie51'));
    await session.loadHistory('mom', latest: true);
    expect(session.messages('mom').length, 50);
    expect(session.messages('mom').first['id'], 'tie02');
    expect(session.messages('mom').last['id'], 'tie51');

    await session.loadHistory('mom');
    expect(session.messages('mom').map((message) => message['id']), [
      'tie00',
      'tie01',
    ]);
  });
  test(
    'receipt refresh updates an old message without a new history sequence',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final store = _LiveChatStore();
      final reads = _LiveReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      addTearDown(session.dispose);
      await session.start();
      await session.send('mom', 'Hello');
      await session.synchronize();
      final sentId = store.messageRows.single['id'];
      final storedMessage = store.documents.values.singleWhere(
        (row) => row['id'] == sentId,
      );
      storedMessage['receipts'] = {
        'mom': {'deliveredAt': 123, 'readAt': 456},
      };
      await session.synchronize();
      expect(session.messages('mom').single['receipts']['mom']['readAt'], 456);
      expect(store.messageRows, hasLength(1));
    },
  );

  test(
    'marking read persists locally while a network fetch is stalled',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var index = 0; index < 10; index++) {
        api.messages.add({
          'id': 'incoming$index',
          'conversationId': 'mom',
          'participants': {'child': api.epoch, 'mom': 'p'},
          'senderUid': 'mom',
          'sequence': index + 1,
          'sentAt': now,
          'expiresAt': now + 86400000,
          'text': 'Question',
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        });
      }
      final reads = _LiveReads(api, _LiveChatStore())..attach();
      var checks = 0;
      var localAllowed = true;
      var remoteAllowed = true;
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        localDeviceAdmission: (_) async => localAllowed,
        deviceAdmission: (_) async {
          checks++;
          return remoteAllowed;
        },
      );
      addTearDown(session.dispose);
      await session.start();
      final entered = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      reads
        ..pageEntered = entered
        ..pageRelease = release;
      final sync = session.synchronize();
      await entered.future.timeout(const Duration(seconds: 1));
      checks = 0;
      expect(
        await session.markRead('mom').timeout(const Duration(seconds: 1)),
        true,
      );
      expect(checks, 0);
      localAllowed = false;
      expect(await session.markRead('mom'), isFalse);
      await session.saveDraft('mom', 'blocked-local');
      expect(await db.draft(session.scope!, 'mom'), isEmpty);
      expect(checks, 0);
      localAllowed = true;
      await session.saveDraft('mom', 'local-only');
      expect(await db.draft(session.scope!, 'mom'), 'local-only');
      expect(checks, 0);
      expect(session.messages('mom'), hasLength(10));
      expect(
        session
            .messages('mom')
            .every((message) => message['_localRead'] == true),
        true,
      );
      expect(await db.receipts(session.scope!), isNotEmpty);
      remoteAllowed = false;
      release.complete();
      await sync;
      // Local work remains durable, but neither sync nor targeted ACK may
      // use an unavailable/superseded remote admission.
      await session.synchronize();
      expect(await db.receipts(session.scope!), isNotEmpty);
      expect(checks, greaterThan(0));
      remoteAllowed = true;
      await session.synchronize();
      expect(await db.receipts(session.scope!), isEmpty);
    },
  );
  test(
    'A to B to A waits for old A cleanup before opening the new A session',
    () async {
      final db = _ClearGate();
      addTearDown(db.close);
      final api = FamilyChatTestApi('a');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      reads.currentUidOverride = () => api.uid;
      final runtime = FamilyChatRuntime(db, chatReader: reads);
      addTearDown(runtime.dispose);
      await runtime.update('a', true);
      await runtime.session!.saveDraft('mom', 'Old A');
      db.held = true;
      reads.currentUidOverride = () => 'b';
      final toB = runtime.update('b', true);
      await db.entered.future;
      reads.currentUidOverride = () => 'a';
      final toA = runtime.update('a', true);
      expect(runtime.session, isNull);
      db.release.complete();
      await Future.wait([toB, toA]);
      expect(runtime.session!.uid, 'a');
      expect(runtime.session!.draft('mom'), '');
      await runtime.session!.saveDraft('mom', 'New A');
      await Future<void>.delayed(Duration.zero);
      expect(await db.draft(runtime.session!.scope!, 'mom'), 'New A');
    },
  );

  testWidgets(
    'clearing the field during draft preflight preserves the captured send and never substitutes OK',
    (tester) async {
      final db = _DraftGateDb();
      final api = FamilyChatTestApi('child');
      final store = _LiveChatStore();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: _LiveReads(api, store)..attach(),
      );
      try {
        await session.start();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('pl'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: FamilyChatConversation(isCaregiver: false, session: session),
          ),
        );
        await tester.enterText(find.byType(TextField), 'Original snapshot');
        await tester.pump();
        db.holdNextDraft = true;
        await tester.tap(find.byTooltip('Wyślij wiadomość'));
        await db.entered.future;
        await tester.enterText(find.byType(TextField), '');
        db.release.complete();
        await tester.pumpAndSettle();
        await session.synchronize();
        expect(store.messageRows.single['text'], 'Original snapshot');
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
      } finally {
        if (!db.release.isCompleted) db.release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await session.synchronize();
        session.dispose();
        await db.close();
      }
    },
  );
  testWidgets(
    'closing during enqueue handoff cannot persist the already consumed composer again',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final release = Completer<void>();
      final entered = Completer<void>();
      final store = _LiveChatStore()
        ..commitGate = release
        ..commitEntered = entered;
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: _LiveReads(FamilyChatTestApi('child'), store)..attach(),
      );
      try {
        await session.start();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('pl'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: FamilyChatConversation(isCaregiver: false, session: session),
          ),
        );
        await tester.enterText(find.byType(TextField), 'Handoff');
        await tester.pump();
        await tester.tap(find.byTooltip('Wyślij wiadomość'));
        await entered.future;
        expect(await db.draft(session.scope!, 'mom'), '');
        await tester.pumpWidget(const SizedBox.shrink());
        expect(session.draft('mom'), '');
        expect(await db.draft(session.scope!, 'mom'), '');
        release.complete();
        await session.synchronize();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('pl'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: FamilyChatConversation(isCaregiver: false, session: session),
          ),
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
      } finally {
        if (!release.isCompleted) release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await session.synchronize();
        session.dispose();
        await db.close();
      }
    },
  );
  testWidgets(
    'stalled Firestore write and a double tap consume the composer once',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final writeGate = Completer<void>();
      final store = _LiveChatStore()
        ..commitGate = writeGate
        ..commitEntered = Completer<void>();
      final reads = _LiveReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      await tester.enterText(find.byType(TextField), 'Tylko raz');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij wiadomość'));
      await store.commitEntered!.future;
      await tester.tap(find.byTooltip('Wyślij wiadomość'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
      expect(await db.draft(session.scope!, 'mom'), '');
      expect(
        session.messages('mom').where((row) => row['text'] == 'Tylko raz'),
        hasLength(1),
      );
      expect(store.batchCount, 1);
      expect(store.messageRows, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
      writeGate.complete();
      await session.synchronize();
      await tester.pumpAndSettle();
      expect(api.messages, hasLength(1));
      expect(store.messageRows, hasLength(1));
      expect(await db.outbox(session.scope!), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'closing immediately persists the full draft and sending a shortcut does not replace it',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      await tester.enterText(find.byType(TextField), 'Nieukończony szkic ');
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      expect(session.draft('mom'), 'Nieukończony szkic ');
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Nieukończony szkic ',
      );
      await tester.tap(find.byTooltip('Szybka odpowiedź'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Już patrzę').first);
      await tester.pumpAndSettle();
      expect(store.messageRows.single['text'], 'Już patrzę');
      expect(store.messageRows.single['kind'], 'text');
      expect(api.sendRequests, 0);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Nieukończony szkic ',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      expect(await db.draft(session.scope!, 'mom'), 'Nieukończony szkic ');
      session.dispose();
      await db.close();
    },
  );
  test(
    'unknown identity hides the session without deleting drafts and resumes after revalidation',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      reads.currentUidOverride = () => api.uid;
      final runtime = FamilyChatRuntime(db, chatReader: reads);
      addTearDown(runtime.dispose);
      await runtime.update('child', true);
      final old = runtime.session!;
      await old.saveDraft('mom', 'Preserved');
      runtime.suspendIdentity();
      expect(runtime.session, isNull);
      expect(old.enabled, isFalse);
      expect(await db.draft(old.scope!, 'mom'), 'Preserved');
      await runtime.update('child', true);
      expect(runtime.session!.enabled, isTrue);
      expect(runtime.session!.draft('mom'), 'Preserved');
    },
  );
  testWidgets(
    'draft persistence is not queued behind a stalled network fetch',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      reads.currentUidOverride = () => api.uid;
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      final entered = Completer<void>();
      final release = Completer<void>();
      reads
        ..pageEntered = entered
        ..pageRelease = release;
      final syncing = session.synchronize();
      await entered.future;
      await session.saveDraft('mom', 'Saved while HTTP waits');
      expect(await db.draft(session.scope!, 'mom'), 'Saved while HTTP waits');
      expect(release.isCompleted, isFalse);
      release.complete();
      await syncing;
      expect(session.draft('mom'), 'Saved while HTTP waits');
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'late initial history scrolls to newest before marking only visible messages read',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ListenableBuilder(
            listenable: session,
            builder: (context, _) =>
                FamilyChatConversation(isCaregiver: false, session: session),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pageEntered = Completer<void>();
      final pageRelease = Completer<void>();
      reads
        ..pageEntered = pageEntered
        ..pageRelease = pageRelease;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var index = 0; index < 30; index++) {
        api.messages.add({
          'id': 'incoming$index',
          'conversationId': 'direct_opaque',
          'targetUid': 'mom',
          'participants': {'child': api.epoch, 'mom': 'p'},
          'senderUid': 'mom',
          'text': 'Wiadomość $index z dłuższej historii rozmowy rodzinnej',
          'kind': 'text',
          'answers': [],
          'sequence': index + 1,
          'sentAt': now,
          'expiresAt': now + 86400000,
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        });
      }
      final fetching = session.synchronize();
      await pageEntered.future.timeout(const Duration(seconds: 1));
      await tester.pump();
      final scope = session.scope!;
      expect(await db.locallyRead(scope, 'incoming29'), isFalse);
      expect(await db.locallyRead(scope, 'incoming0'), isFalse);
      pageRelease.complete();
      await fetching;
      await tester.pumpAndSettle();
      await session.synchronize();
      await tester.pumpAndSettle();
      expect(await db.locallyRead(scope, 'incoming29'), isTrue);
      expect(await db.locallyRead(scope, 'incoming0'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'foreground chat uses one Firestore watch without periodic Home polling',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final runtime = FamilyChatRuntime(db, chatReader: reads);
      addTearDown(() async {
        runtime.dispose();
        for (final controller in reads.directWatchControllers) {
          await controller.close();
        }
        for (final controller in reads.inboxWatchControllers) {
          await controller.close();
        }
        await db.close();
      });
      await runtime.update('child', true);
      runtime.setForeground(true);
      final homeReads = reads.configurationRequests;
      await tester.pump(const Duration(seconds: 17));
      expect(reads.configurationRequests, homeReads);
      expect(reads.directWatchRequests, 1);
      expect(reads.inboxWatchRequests, 0);

      runtime.setChatVisible(true);
      await runtime.session!.synchronize();
      expect(reads.directWatchRequests, 1);
      expect(reads.inboxWatchRequests, 1);
      final visibleReads = reads.configurationRequests;
      await tester.pump(const Duration(seconds: 9));
      expect(reads.configurationRequests, visibleReads);
      expect(reads.directWatchRequests, 1);
      expect(reads.inboxWatchRequests, 1);
      expect(reads.directWatchCancellations, 0);

      runtime.setChatVisible(false);
      expect(reads.directWatchCancellations, 0);
      expect(reads.inboxWatchCancellations, 1);
      runtime.setForeground(false);
      expect(reads.directWatchCancellations, greaterThan(0));
      final closedReads = reads.configurationRequests;
      await tester.pump(const Duration(seconds: 17));
      expect(reads.configurationRequests, closedReads);
    },
  );
  testWidgets(
    'a popped conversation stops suppressing dashboard notifications immediately',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final runtime = FamilyChatRuntime(db);
      addTearDown(() async {
        runtime.dispose();
        await db.close();
      });
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('Dashboard')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Conversation')),
      );
      unawaited(navigator.currentState!.push(route));
      await tester.pumpAndSettle();
      runtime.trackChatRoute(route);
      expect(runtime.conversationVisible, isTrue);

      navigator.currentState!.pop();
      expect(runtime.conversationVisible, isFalse);
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'connected history labels actual dates instead of marking every message today',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      for (final day in [16, 17]) {
        api.messages.add({
          'id': 'day$day',
          'conversationId': 'direct',
          'targetUid': 'mom',
          'participants': {'child': api.epoch, 'mom': 'p'},
          'senderUid': 'child',
          'text': 'Message $day',
          'kind': 'text',
          'answers': [],
          'sequence': day - 15,
          'sentAt': DateTime(2026, 11, day, 12).millisecondsSinceEpoch,
          'expiresAt': DateTime(2100).millisecondsSinceEpoch,
          'receipts': <String, dynamic>{},
        });
      }
      final reads = FamilyChatTestFirestoreReads(
        api,
        FamilyChatTestFirestoreStore(),
      )..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(
            isCaregiver: false,
            session: session,
            initialTarget: 'mom',
          ),
        ),
      );
      expect(find.text('16.11.2026'), findsOneWidget);
      expect(find.text('17.11.2026'), findsOneWidget);
      expect(find.text('Dzisiaj'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await session.synchronize();
      session.dispose();
      await db.close();
    },
  );
  testWidgets(
    'connected view renders roster names and routes typed text without demo messages or watch simulation',
    (tester) async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      final api = FamilyChatTestApi('child');
      final store = FamilyChatTestFirestoreStore();
      final reads = FamilyChatTestFirestoreReads(api, store)..attach();
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
      );
      await session.start();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: FamilyChatConversation(isCaregiver: false, session: session),
        ),
      );
      expect(find.text('Ola'), findsOneWidget);
      expect(find.text('Mama'), findsNothing);
      expect(find.text('Kuba'), findsNothing);
      expect(find.byTooltip('Podgląd zegarka'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Zjadłem śniadanie ');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij wiadomość'));
      await tester.pumpAndSettle();
      expect(store.messageRows.single['text'], 'Zjadłem śniadanie');
      expect(store.messageRows.single['kind'], 'text');
      expect(api.sendRequests, 0);
      expect(await db.outbox(session.scope!), isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
      expect(find.text('Zjadłem śniadanie'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      await db.close();
      expect(tester.takeException(), isNull);
    },
  );
}
