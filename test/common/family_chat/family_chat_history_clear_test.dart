import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _HistoryFixture {
  final String uid = 'child';
  String familyId = 'f';
  String epoch = 'e';
  bool offlineConfig = false;
  bool accountEnabled = true;
  bool loseResponse = false;
  bool conflict = false;
  int? staleConfig;
  Map<String, bool?>? unreadByTarget;
  final conversationSummaryOverrides = <String, Object?>{};
  final messages = <Map<String, dynamic>>[];
  String? heldOperation;
  Completer<void>? operationEntered, operationRelease;
  final attempts = <Map<String, Object?>>[];
  final receipts = <Object?, int>{};
  late final _HistoryFirestore firestore = _HistoryFirestore(this);
  int generation = 0;
}

class _HistoryReads extends Fake implements FirestoreFamilyChatReads {
  _HistoryReads(this.api, this.store);
  final _HistoryFixture api;
  final _HistoryFirestore store;

  @override
  FirebaseFirestore get firestore => store;

  @override
  String? Function() get currentUid =>
      () => api.uid;

  Future<void> _hold(String operation) async {
    if (api.heldOperation != operation) return;
    api.heldOperation = null;
    api.operationEntered!.complete();
    await api.operationRelease!.future;
  }

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async {
    await _hold('getFamilyChatConfig');
    if (api.offlineConfig) throw const CallableFailure('unavailable');
    final remoteGeneration = store.generationFor(api.familyId, api.epoch);
    return {
      'uid': uid,
      'familyId': api.familyId,
      'epoch': api.epoch,
      'serverTime': DateTime.now().millisecondsSinceEpoch,
      'historyGeneration': api.staleConfig ?? remoteGeneration,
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
          'role': 'child',
          'displayName': 'Dziecko',
          'epoch': api.epoch,
        },
        {
          'uid': 'mom',
          'role': 'managingCaregiver',
          'displayName': 'Opiekun',
          'epoch': 'p',
        },
      ],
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
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final target = request['targetUid'];
    final conversation = target == 'family' ? 'family' : 'mom';
    final after = request['after'] as int? ?? 0;
    final before = request['before'] as int?;
    final rows =
        api.messages
            .where(
              (row) =>
                  row['conversationId'] == conversation &&
                  (before == null
                      ? (row['sequence'] as int) > after
                      : (row['sequence'] as int) < before),
            )
            .map((row) => Map<String, dynamic>.of(row))
            .toList()
          ..sort(
            (a, b) => (a['sequence'] as int).compareTo(b['sequence'] as int),
          );
    return {
      'messages': rows,
      'cursor': rows.lastOrNull?['sequence'] ?? after,
      'cursorId': rows.lastOrNull?['id'],
      'oldestCursor': rows.firstOrNull?['sequence'] ?? 9007199254740991,
      'hasMore': false,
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
    await _hold('fetchFamilyChatConversations');
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final rows = [
      for (final entry in (api.unreadByTarget ?? {}).entries)
        {
          'id': entry.key == 'family' ? 'family' : 'mom',
          'targetUid': entry.key,
          'displayName': entry.key == 'family' ? 'Rodzina' : 'Opiekun',
          'active': true,
          'hasUnread': entry.value,
        },
    ].where((row) => (row['id'] as String).compareTo(after) > 0).toList();
    return {
      'conversations': rows,
      'cursor': rows.lastOrNull?['id'] ?? after,
      'hasMore': false,
      'serverTime': serverNow,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'historyGeneration':
          api.conversationSummaryOverrides['historyGeneration'] ??
          config['historyGeneration'],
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
      for (final row in api.messages)
        if (ids.contains(row['id']) && row['conversationId'] == conversationId)
          Map<String, dynamic>.of(row),
    ],
    'serverTime': DateTime.now().millisecondsSinceEpoch,
  };

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async => {'items': null, 'revision': 0, 'order': [], 'orderRevision': 0};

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

class _HistoryFirestore extends Fake implements FirebaseFirestore {
  _HistoryFirestore(this.api);
  final _HistoryFixture api;
  final documents = <String, Map<String, dynamic>>{};
  int transactionCalls = 0;

  int generationFor(String familyId, String epoch) {
    final row = documents['familyChatAccounts/${api.uid}'];
    if (row?['historyFamilyId'] != familyId || row?['historyEpoch'] != epoch) {
      return 0;
    }
    return row?['historyGeneration'] as int? ?? 0;
  }

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _HistoryCollection(this, path);

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _HistoryDocument(this, path);

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    transactionCalls++;
    if (api.conflict) {
      api.conflict = false;
      final path = 'familyChatAccounts/${api.uid}';
      final account = documents[path];
      documents[path] = {
        ...?account,
        'historyFamilyId': api.familyId,
        'historyEpoch': api.epoch,
        'historyGeneration': generationFor(api.familyId, api.epoch) + 1,
      };
    }
    final transaction = _HistoryTransaction(this);
    late final T result;
    try {
      result = await transactionHandler(transaction);
      transaction.commit();
    } finally {
      final clearPath = transaction.readPaths
          .where((path) => path.contains('/chatOperationReceipts/clear_'))
          .firstOrNull;
      if (clearPath != null) {
        api.attempts.add({'operationId': clearPath.split('clear_').last});
      }
    }
    api.generation = generationFor(api.familyId, api.epoch);
    final loseResponse = api.loseResponse;
    api.loseResponse = false;
    if (loseResponse)
      throw FirebaseException(plugin: 'test', code: 'unavailable');
    return result;
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _HistoryCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _HistoryCollection(this.store, this.path);
  final _HistoryFirestore store;
  @override
  final String path;

  @override
  String get id => path.split('/').last;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _HistoryDocument(store, '$path/${id ?? 'auto${store.documents.length}'}');

  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _HistoryCollection(store, '${this.path}/$path');
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _HistoryDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _HistoryDocument(this.store, this.path);
  final _HistoryFirestore store;
  @override
  final String path;

  @override
  String get id => path.split('/').last;

  @override
  FirebaseFirestore get firestore => store;

  @override
  CollectionReference<Map<String, dynamic>> get parent => _HistoryCollection(
    store,
    path.split('/').take(path.split('/').length - 1).join('/'),
  );

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _HistoryCollection(store, '${this.path}/$path');
}

class _HistoryTransaction extends Fake implements Transaction {
  _HistoryTransaction(this.store);
  final _HistoryFirestore store;
  final readPaths = <String>[];
  final writes = <({String path, Map<String, dynamic> data, bool merge})>[];

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) async {
    readPaths.add(documentReference.path);
    return _HistorySnapshot<T>(store.documents[documentReference.path] as T?);
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    writes.add((
      path: documentReference.path,
      data: Map<String, dynamic>.from(data as Map),
      merge: options?.merge ?? false,
    ));
    return this;
  }

  @override
  Transaction update(
    DocumentReference documentReference,
    Map<Object, Object?> data,
  ) {
    writes.add((
      path: documentReference.path,
      data: Map<String, dynamic>.from(data),
      merge: true,
    ));
    return this;
  }

  void commit() {
    for (final write in writes) {
      store.documents[write.path] = {
        if (write.merge) ...?store.documents[write.path],
        ...write.data,
      };
      if (write.path.contains('/chatOperationReceipts/clear_')) {
        final row = write.data;
        store.api.receipts[row['operationId']] = row['generation'] as int;
      }
    }
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _HistorySnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _HistorySnapshot(this.value);
  final T? value;
  @override
  bool get exists => value != null;
  @override
  T? data() => value;
}

Map<String, dynamic> _message(String id, int generation, int sequence) => {
  'id': id,
  'conversationId': 'family',
  'senderUid': 'mom',
  'participants': {'child': 'e', 'mom': 'p'},
  'sentAt': DateTime.now().millisecondsSinceEpoch,
  'expiresAt': DateTime.now().millisecondsSinceEpoch + 7 * 86400000,
  'sequence': sequence,
  'historyGeneration': generation,
  'kind': 'text',
  'text': id,
  'receipts': {'child': {}},
};

FamilyChatSession _session(_HistoryFixture api, FamilyChatDatabase database) =>
    FamilyChatSession(
      uid: api.uid,
      db: database,
      isCurrentAccount: () => true,
      chatReader: _HistoryReads(api, api.firestore),
    );

void main() {
  test(
    'lost clear response survives SQLite restart and rejects old writes',
    () async {
      final directory = Directory.systemTemp.createTempSync('chat-history-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/chat.sqlite');
      final firstDb = FamilyChatDatabase(NativeDatabase(file));
      final api = _HistoryFixture()..messages.add(_message('old', 0, 1));
      final first = _session(api, firstDb);
      await first.start(foreground: true, chatVisible: true);
      first.focusConversation('family');
      await first.synchronize();
      final scope = first.scope!;
      expect(first.messages('family').single['id'], 'old');
      await first.saveDraft('family', 'private draft');
      final now = first.serverNow;
      expect(
        await firstDb.saveMessage(
          scope,
          'family',
          _message('pending-before-clear', 0, 2),
          serverNow: now,
        ),
        isTrue,
      );
      await firstDb.setMetadata('outcome:$scope:prior', {
        'id': 'prior',
        'state': 'unknown',
        'target': 'family',
        'createdAt': now,
      });
      await firstDb.setMetadata('chatOpen', {'scope': scope});
      await firstDb.rememberNotification(scope, 1, 'stamp', tag: 'notice');
      api.loseResponse = true;
      first.stageDraft('family', 'edited private draft');
      await first.clearHistory(scope, 0);
      await first.saveDraft('family', 'edited private draft', edited: false);
      await first.synchronize();
      expect(first.historyClearPending, isTrue);
      expect(first.messages('family').map((m) => m['id']), ['prior']);
      expect(first.messages('family').single['redactedOutcome'], isTrue);
      final operationId =
          (await firstDb.historyState(scope))['intent']['operationId']
              as String;
      expect(first.draft('family'), 'edited private draft');
      expect(await firstDb.draft(scope, 'family'), 'edited private draft');
      expect(await firstDb.metadata('chatOpen'), isNull);
      expect(await firstDb.historyCancellationIntents(scope), [
        (id: 1, tag: 'notice'),
      ]);
      expect(
        await firstDb.saveMessage(scope, 'family', _message('late', 0, 1)),
        isFalse,
      );
      first.dispose();
      await firstDb.close();

      final db = FamilyChatDatabase(NativeDatabase(file));
      addTearDown(db.close);
      final notices = await db.historyCancellationIntents(scope);
      expect(notices, [(id: 1, tag: 'notice')]);
      // The platform acknowledges cancellation before fenced admission.
      await db.confirmCancelled(notices.single);
      final next = _session(api, db);
      addTearDown(next.dispose);
      api.offlineConfig = true;
      await next.start(foreground: true, chatVisible: true);
      next.focusConversation('family');
      await Future<void>.delayed(Duration.zero);
      expect(next.historyClearPending, isTrue);
      expect(next.messages('family').map((m) => m['id']), ['prior']);
      expect(
        (await db.historyState(scope))['intent']['operationId'],
        operationId,
      );
      expect(next.draft('family'), 'edited private draft');
      api.offlineConfig = false;
      api.messages.add(_message('new', 1, 2));
      await next.synchronize();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await next.synchronize();
      expect(api.firestore.transactionCalls, greaterThanOrEqualTo(2));
      expect(api.generation, 1);
      expect(next.historyClearPending, isFalse);
      expect(next.messages('family').map((m) => m['id']), ['new', 'prior']);
      expect(api.receipts, {operationId: 1});

      api.staleConfig = 0;
      await next.synchronize();
      expect(next.config?['historyGeneration'], 1);
      expect(next.messages('family').map((m) => m['id']), ['new', 'prior']);
    },
  );

  test('clear persists before an older config request completes', () async {
    final directory = Directory.systemTemp.createTempSync('chat-history-held-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/chat.sqlite');
    final firstDb = FamilyChatDatabase(NativeDatabase(file));
    final api = _HistoryFixture()..messages.add(_message('old', 0, 1));
    final first = _session(api, firstDb);
    await first.start();
    final scope = first.scope!;
    api
      ..heldOperation = 'getFamilyChatConfig'
      ..operationEntered = Completer<void>()
      ..operationRelease = Completer<void>();
    final earlierSync = first.synchronize();
    await api.operationEntered!.future;
    await first.clearHistory(scope, 0);
    expect(first.historyClearPending, isTrue);
    expect(first.messages('family'), isEmpty);
    expect(api.attempts, isEmpty);
    first.dispose();
    await firstDb.close();

    final db = FamilyChatDatabase(NativeDatabase(file));
    addTearDown(db.close);
    final restarted = _session(api, db);
    addTearDown(restarted.dispose);
    api.offlineConfig = true;
    await restarted.start();
    expect(restarted.historyClearPending, isTrue);
    expect(restarted.messages('family'), isEmpty);
    expect((await db.historyState(scope))['minimum'], 1);
    api.operationRelease!.complete();
    await earlierSync;
    expect(api.attempts, isEmpty);
  });

  test(
    'a late old-generation summary cannot restore a cleared badge',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _HistoryFixture()..unreadByTarget = {'family': true};
      final session = _session(api, db);
      addTearDown(session.dispose);
      await session.start();
      expect(session.hasUnreadIn('family'), isTrue);
      api
        ..heldOperation = 'fetchFamilyChatConversations'
        ..operationEntered = Completer<void>()
        ..operationRelease = Completer<void>();
      final sync = session.synchronize();
      await api.operationEntered!.future;
      await session.clearHistory(session.scope!, 0);
      expect(session.hasUnreadIn('family'), isNull);
      api.conversationSummaryOverrides['historyGeneration'] = 0;
      api.operationRelease!.complete();
      await sync;
      expect(api.generation, 1);
      expect(session.hasUnreadIn('family'), isNull);

      api.conversationSummaryOverrides.clear();
      api.unreadByTarget!['family'] = false;
      await session.synchronize();
      expect(session.hasUnreadIn('family'), isFalse);
    },
  );

  test(
    'a settings observation hides history while configuration is held',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _HistoryFixture()..messages.add(_message('old', 0, 1));
      final session = _session(api, db);
      addTearDown(session.dispose);
      await session.start();
      expect(session.messages('family').single['id'], 'old');
      api
        ..heldOperation = 'getFamilyChatConfig'
        ..operationEntered = Completer<void>()
        ..operationRelease = Completer<void>();
      final sync = session.synchronize();
      await api.operationEntered!.future;
      final confirmed = {
        'uid': api.uid,
        'familyId': 'f',
        'epoch': api.epoch,
        'historyGeneration': 1,
      };
      session.reconcileConfirmedHistory({...confirmed, 'uid': 'other'});
      session.reconcileConfirmedHistory({...confirmed, 'epoch': 'other'});
      expect(session.messages('family').single['id'], 'old');
      await db.observeHistoryGeneration(session.scope!, 1);
      session.reconcileConfirmedHistory(confirmed);
      expect(session.messages('family'), isEmpty);
      api.operationRelease!.complete();
      await sync;
      expect(session.messages('family'), isEmpty);
      expect(await db.message(session.scope!, 'old'), isNull);
    },
  );

  test(
    'CAS conflict requires a fresh gesture and never rebases the operation',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _HistoryFixture()..messages.add(_message('old', 0, 1));
      final session = _session(api, db);
      addTearDown(session.dispose);
      await session.start();
      final scope = session.scope!;
      api.conflict = true;
      await session.clearHistory(scope, 0);
      await session.synchronize();
      expect(session.historyClearConflict, isTrue);
      expect(session.canClearHistory, isFalse);
      expect(session.messages('family'), isEmpty);
      await session.synchronize();
      expect(session.canClearHistory, isTrue);
      expect(api.attempts, hasLength(1));
      await expectLater(session.clearHistory(scope, 0), throwsStateError);
      await session.clearHistory(scope, 1);
      await session.synchronize();
      expect(api.attempts, hasLength(2));
      expect(
        api.attempts.first['operationId'],
        isNot(api.attempts.last['operationId']),
      );
      expect(api.generation, 2);
      expect(session.historyClearConflict, isFalse);
    },
  );

  test(
    'OFF pauses a retained intent and an epoch change discards it',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _HistoryFixture();
      final session = _session(api, db);
      addTearDown(session.dispose);
      await session.start();
      final scope = session.scope!;
      api.loseResponse = true;
      await session.clearHistory(scope, 0);
      await session.synchronize();
      api.accountEnabled = false;
      await session.synchronize();
      expect(session.enabled, isFalse);
      expect((await db.historyState(scope))['intent'], isNotNull);
      expect(api.attempts, hasLength(1));
      api
        ..accountEnabled = true
        ..generation = 0
        ..epoch = 'new-epoch';
      await session.synchronize();
      expect(session.enabled, isTrue);
      expect(await db.historyState(scope), isEmpty);
      expect(api.attempts, hasLength(1));
    },
  );
}
