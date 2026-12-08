import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_push_devices.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

class _DelayedDb extends FamilyChatDatabase {
  _DelayedDb() : super(NativeDatabase.memory());
  bool hold = false;
  final entered = Completer<void>();
  final released = Completer<void>();
  @override
  Future<bool> saveMessage(
    String scope,
    String target,
    Map<String, dynamic> message, {
    int? serverNow,
  }) async {
    if (hold) {
      entered.complete();
      await released.future;
    }
    return super.saveMessage(scope, target, message, serverNow: serverNow);
  }
}

class _MemoryFirestore extends Fake implements FirebaseFirestore {
  final documents = <String, Map<String, dynamic>>{};
  final pendingDocumentPaths = <String>{};
  final pendingWrites = <Completer<void>>[];
  final changes = StreamController<List<Map<String, dynamic>>>.broadcast();
  int now = 1000000;
  int _autoId = 0;
  int _sequence = 0;
  int batchCount = 0, writeCount = 0, commitCount = 0;
  bool offlineWrites = false;
  Object? beforeCommitFailure, afterCommitFailure, transactionFailure;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _MemoryCollection(this, path);

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _MemoryDocument(this, path);

  @override
  WriteBatch batch() {
    batchCount++;
    return _MemoryBatch(this);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final failure = transactionFailure;
    if (failure != null) throw failure;
    return transactionHandler(_MemoryTransaction(this));
  }

  Future<void> commit(List<({String path, Map<String, dynamic> data})> writes) {
    commitCount++;
    final early = beforeCommitFailure;
    if (early != null) throw early;
    for (final write in writes) {
      final normalized = _normalize(write.data) as Map<String, dynamic>;
      final conversation = _conversationForPath(write.path);
      final message = {
        ...normalized,
        'createdAt': now,
        'sentAt': now,
        'sequence': ++_sequence,
        'historyGeneration': 0,
        'policyRevision': 0,
        'expiresAt': now + 7 * 86400000,
      };
      if (conversation != null) message['conversationId'] = conversation;
      documents[write.path] = message;
    }
    changes.add(messageRows);
    final late = afterCommitFailure;
    if (late != null) throw late;
    if (!offlineWrites) return Future<void>.value();
    final pending = Completer<void>();
    pendingWrites.add(pending);
    return pending.future;
  }

  Future<void> confirmPendingWrites() async {
    offlineWrites = false;
    final pending = List<Completer<void>>.of(pendingWrites);
    pendingWrites.clear();
    for (final write in pending) {
      if (!write.isCompleted) write.complete();
    }
  }

  List<Map<String, dynamic>> get messageRows => [
    for (final entry in documents.entries)
      if (entry.key.contains('/chat/') && entry.key.contains('/messages/'))
        if ((entry.value['expiresAt'] as int? ?? 0) > now)
          Map<String, dynamic>.of(entry.value)
            ..['id'] = entry.key.split('/').last,
  ];

  String? _conversationForPath(String path) {
    final parts = path.split('/');
    final index = parts.indexOf('chat');
    return index >= 0 && index + 1 < parts.length ? parts[index + 1] : null;
  }

  Object? _normalize(Object? value) {
    if (value is FieldValue) return now;
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _normalize(entry.value),
      };
    }
    if (value is List) return value.map(_normalize).toList();
    return value;
  }

  void _update(String path, Map<Object, Object?> updates) {
    final row = Map<String, dynamic>.of(documents[path] ?? const {});
    for (final entry in updates.entries) {
      final components = entry.key is FieldPath
          ? (entry.key as FieldPath).components
          : [entry.key as String];
      var parent = row;
      for (final component in components.take(components.length - 1)) {
        parent = (parent[component] as Map?)?.cast<String, dynamic>() ?? {};
        row[component] = parent;
      }
      parent[components.last] = _normalize(entry.value);
    }
    documents[path] = row;
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _MemoryCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _MemoryCollection(this.firestore, this.path);
  final _MemoryFirestore firestore;
  @override
  final String path;

  @override
  String get id => path.split('/').last;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _MemoryDocument(firestore, '$path/${id ?? 'auto${++firestore._autoId}'}');
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _MemoryDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _MemoryDocument(this.owner, this.path);
  final _MemoryFirestore owner;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  FirebaseFirestore get firestore => owner;
  @override
  CollectionReference<Map<String, dynamic>> get parent => _MemoryCollection(
    owner,
    path.split('/').take(path.split('/').length - 1).join('/'),
  );
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _MemoryCollection(owner, '${this.path}/$path');

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _MemorySnapshot<Map<String, dynamic>>(
    owner.documents[path],
    id: id,
    hasPendingWrites: owner.pendingDocumentPaths.contains(path),
  );
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _MemorySnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _MemorySnapshot(
    this.value, {
    this.id = '',
    this.hasPendingWrites = false,
    this.documentReference,
  });
  final DocumentReference<T>? documentReference;
  @override
  DocumentReference<T> get reference => documentReference!;
  final T? value;
  @override
  final String id;
  final bool hasPendingWrites;
  @override
  bool get exists => value != null;
  @override
  T? data() => value;
  @override
  SnapshotMetadata get metadata => _MemorySnapshotMetadata(hasPendingWrites);
}

class _MemorySnapshotMetadata extends Fake implements SnapshotMetadata {
  _MemorySnapshotMetadata(this.hasPendingWrites);
  @override
  final bool hasPendingWrites;
  @override
  bool get isFromCache => false;
}

class _MemoryBatch extends Fake implements WriteBatch {
  _MemoryBatch(this.firestore);
  final _MemoryFirestore firestore;
  final writes = <({String path, Map<String, dynamic> data})>[];

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    firestore.writeCount++;
    writes.add((
      path: document.path,
      data: Map<String, dynamic>.from(data as Map),
    ));
  }

  @override
  Future<void> commit() => firestore.commit(writes);
}

class _MemoryTransaction extends Fake implements Transaction {
  _MemoryTransaction(this.firestore);
  final _MemoryFirestore firestore;

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) async => _MemorySnapshot<T>(
    firestore.documents[documentReference.path] as T?,
    documentReference: documentReference,
  );

  @override
  Transaction delete(DocumentReference documentReference) {
    firestore.documents.remove(documentReference.path);
    return this;
  }

  @override
  Transaction update(
    DocumentReference documentReference,
    Map<Object, Object?> data,
  ) {
    firestore._update(documentReference.path, data);
    return this;
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    firestore.documents[documentReference.path] = Map<String, dynamic>.from(
      firestore._normalize(data) as Map,
    );
    return this;
  }
}

class _PersistenceReads extends Fake implements FirestoreFamilyChatReads {
  _PersistenceReads(this.uid, this.store);
  final String uid;
  final _MemoryFirestore store;
  String familyId = 'f', epoch = 'e';
  bool offlineConfig = false;
  bool authUnavailable = false;

  @override
  String? Function() get currentUid =>
      () => uid;

  @override
  FirebaseFirestore get firestore => store;

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String requestedUid) async {
    if (offlineConfig) throw const CallableFailure('unavailable');
    if (authUnavailable) throw const CallableFailure('unauthenticated');
    return {
      'uid': requestedUid,
      'familyId': familyId,
      'epoch': epoch,
      'serverTime': store.now,
      'historyGeneration': 0,
      'account': {'enabled': true, 'revision': 0, 'offGeneration': 0},
      'policy': {
        'enabled': true,
        'retention': 'week',
        'revision': 0,
        'offGeneration': 0,
        'shortenings': [],
      },
      'members': [
        {
          'uid': requestedUid,
          'role': 'child',
          'displayName': 'Dziecko',
          'epoch': epoch,
        },
        {
          'uid': 'mom',
          'role': 'managingCaregiver',
          'displayName': 'Opiekun',
          'epoch': 'm',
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
    final conversation = FirestoreFamilyChatReads.conversations(
      uid,
      config,
    )[target];
    final rows =
        store.documents.entries
            .where(
              (entry) =>
                  entry.key.startsWith(
                    'families/${config['familyId']}/chat/$conversation/messages/',
                  ) &&
                  (entry.value['expiresAt'] as int? ?? 0) > serverNow &&
                  entry.value['conversationId'] == conversation,
            )
            .map(
              (entry) =>
                  Map<String, dynamic>.of(entry.value)
                    ..['id'] = entry.key.split('/').last,
            )
            .toList()
          ..sort(
            (a, b) => (a['sequence'] as int).compareTo(b['sequence'] as int),
          );
    return {
      'messages': rows,
      'cursor': rows.lastOrNull?['sequence'] ?? request['after'] ?? 0,
      'cursorId': rows.lastOrNull?['id'],
      'oldestCursor': rows.firstOrNull?['sequence'] ?? 9007199254740991,
      'hasMore': false,
      'serverTime': serverNow,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'historyGeneration': 0,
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
  }) async => {
    'conversations': [
      {
        'id': FirestoreFamilyChatReads.conversations(uid, config)['mom'],
        'targetUid': 'mom',
        'displayName': 'Opiekun',
        'active': true,
        'hasUnread': false,
      },
      {
        'id': 'family',
        'targetUid': 'family',
        'displayName': 'Rodzina',
        'active': true,
        'hasUnread': false,
      },
    ].where((row) => (row['id'] as String).compareTo(after) > 0).toList(),
    'cursor': after,
    'hasMore': false,
    'serverTime': serverNow,
    'familyId': config['familyId'],
    'epoch': config['epoch'],
    'historyGeneration': 0,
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
  }) async => {
    'messages': [
      for (final entry in store.documents.entries)
        if (entry.key.startsWith(
              'families/$familyId/chat/$conversationId/messages/',
            ) &&
            ids.contains(entry.key.split('/').last) &&
            entry.value['conversationId'] == conversationId)
          Map<String, dynamic>.of(entry.value)
            ..['id'] = entry.key.split('/').last,
    ],
    'serverTime': store.now,
  };

  @override
  Stream<List<Map<String, dynamic>>> watchDirectMessages({
    required String uid,
    required Map<String, dynamic> config,
    required int serverNow,
  }) => Stream<List<Map<String, dynamic>>>.multi((controller) {
    controller.add(store.messageRows);
    final subscription = store.changes.stream.listen(controller.add);
    controller.onCancel = subscription.cancel;
  });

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
  }) async => {'items': null, 'revision': 0, 'order': [], 'orderRevision': 0};
}

void main() {
  test(
    'push slot cleanup preserves the current installation and other accounts',
    () async {
      final firestore = _MemoryFirestore();
      addTearDown(firestore.changes.close);
      final keep = List.filled(43, 'A').join();
      final other = List.filled(43, 'B').join();
      firestore.documents['familyPushDevices/account/slots/0'] = {
        'installationId': keep,
      };
      firestore.documents['familyPushDevices/account/slots/1'] = {
        'installationId': other,
      };
      firestore.documents['familyPushDevices/other-account/slots/0'] = {
        'installationId': other,
      };
      var uid = 'account';
      final slots = FirestoreFamilyPushDevices(firestore, () => uid);
      await slots.revokeOtherInstallations('account', keep);
      expect(
        firestore.documents.keys,
        unorderedEquals([
          'familyPushDevices/account/slots/0',
          'familyPushDevices/other-account/slots/0',
        ]),
      );
      firestore.documents['familyPushDevices/account/slots/2'] = {
        'installationId': other,
      };
      uid = 'other-account';
      await expectLater(
        slots.revokeOtherInstallations('account', keep),
        throwsStateError,
      );
      expect(
        firestore.documents['familyPushDevices/account/slots/2'],
        isNotNull,
      );
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test('message states exclude snapshots with pending local writes', () async {
    final store = _MemoryFirestore();
    const conversationId = 'direct_opaque';
    final confirmedPath = 'families/f/chat/$conversationId/messages/confirmed';
    final pendingPath = 'families/f/chat/$conversationId/messages/pending';
    Map<String, dynamic> message(String text) => {
      'conversationId': conversationId,
      'senderUid': 'mom',
      'sentAt': store.now,
      'expiresAt': store.now + 86400000,
      'policyRevision': 0,
      'text': text,
      'kind': 'text',
      'receipts': {'child': <String, dynamic>{}},
      'historyGenerations': {'child': 0},
      'clientBodyVersion': 1,
      'digest': 'test',
    };
    store.documents[confirmedPath] = message('confirmed');
    store.documents[pendingPath] = message('pending');
    store.pendingDocumentPaths.add(pendingPath);
    final reads = FirestoreFamilyChatReads(store, () => 'child');

    final result = await reads.fetchMessageStates(
      uid: 'child',
      familyId: 'f',
      ids: const ['confirmed', 'pending'],
      policy: {
        'enabled': true,
        'retention': 'week',
        'revision': 0,
        'shortenings': <Object>[],
      },
      conversationId: conversationId,
      allowRequest: () async => true,
    );

    final messages = (result['messages'] as List).cast<Map<String, dynamic>>();
    expect(messages, hasLength(1));
    expect(messages.single['id'], 'confirmed');
    expect(messages.single['text'], 'confirmed');
  });
  test(
    'v1 database migrates in place without losing messages, outbox or drafts',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'family-chat-v1-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/chat.sqlite');
      final raw = sqlite3.open(file.path);
      raw.execute(
        'CREATE TABLE chat_metadata (key TEXT PRIMARY KEY,value TEXT NOT NULL)',
      );
      raw.execute(
        'CREATE TABLE chat_messages (scope TEXT NOT NULL,target TEXT NOT NULL,id TEXT NOT NULL,payload TEXT NOT NULL,expires_at INTEGER,PRIMARY KEY(scope,id))',
      );
      raw.execute(
        'CREATE TABLE chat_outbox (scope TEXT NOT NULL,id TEXT NOT NULL,target TEXT NOT NULL,payload TEXT NOT NULL,expires_at INTEGER NOT NULL,created_at INTEGER NOT NULL,error TEXT,PRIMARY KEY(scope,id))',
      );
      raw.execute(
        'CREATE TABLE chat_drafts (scope TEXT NOT NULL,target TEXT NOT NULL,value TEXT NOT NULL,PRIMARY KEY(scope,target))',
      );
      raw.execute(
        'CREATE TABLE chat_actions (scope TEXT NOT NULL,id TEXT NOT NULL,is_read INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(scope,id))',
      );
      raw.execute(
        'CREATE TABLE chat_tickets (scope TEXT NOT NULL,id TEXT NOT NULL,token TEXT NOT NULL,expires_at INTEGER NOT NULL,PRIMARY KEY(scope,id))',
      );
      raw.execute('INSERT INTO chat_messages VALUES (?,?,?,?,?)', [
        'scope',
        'peer',
        'message',
        jsonEncode({'id': 'message', 'text': 'Saved', 'sequence': 1}),
        null,
      ]);
      raw.execute('INSERT INTO chat_outbox VALUES (?,?,?,?,?,?,?)', [
        'scope',
        'operation',
        'peer',
        jsonEncode({'text': 'Queued'}),
        9999999999999,
        10,
        null,
      ]);
      raw.execute('INSERT INTO chat_drafts VALUES (?,?,?)', [
        'scope',
        'peer',
        'Draft',
      ]);
      raw.execute('PRAGMA user_version=1');
      raw.close();
      final db = FamilyChatDatabase(NativeDatabase(file));
      expect((await db.messages('scope', 'peer')).single['text'], 'Saved');
      expect(
        (await db.outbox('scope')).single.read<String>('payload'),
        contains('Queued'),
      );
      expect(await db.draft('scope', 'peer'), 'Draft');
      await db.queueReceipt('scope', 'message', true);
      expect((await db.messages('scope', 'peer')).single['_localRead'], isTrue);
      await db.close();
    },
  );
  test(
    'invalidate waits for old database writes and leaves no stale account state',
    () async {
      final db = _DelayedDb();
      addTearDown(db.close);
      final firestore = _MemoryFirestore();
      final reads = _PersistenceReads('child', firestore);
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      addTearDown(session.dispose);
      await session.start();
      final oldScope = session.scope!;
      await session.saveDraft('mom', 'Secret draft');
      final config = await reads.fetchConfiguration('child');
      final conversation = FirestoreFamilyChatReads.conversations(
        'child',
        config,
      )['mom']!;
      firestore.documents['families/f/chat/$conversation/messages/remote'] = {
        'id': 'remote',
        'text': 'Private',
        'kind': 'text',
        'conversationId': conversation,
        'senderUid': 'mom',
        'participants': {'child': 'e', 'mom': 'm'},
        'sequence': 1,
        'sentAt': firestore.now,
        'createdAt': firestore.now,
        'expiresAt': firestore.now + 86400000,
        'historyGeneration': 0,
        'receipts': {
          'child': {'deliveredAt': firestore.now, 'readAt': null},
        },
      };
      db.hold = true;
      final syncing = session.synchronize();
      await db.entered.future;
      final clearing = session.invalidate();
      expect(session.draft('mom'), '');
      expect(session.config, isNull);
      expect(session.members, isEmpty);
      expect(session.threads, isEmpty);
      db.released.complete();
      await Future.wait([syncing, clearing]);
      expect(session.active, isFalse);
      expect(session.config, isNull);
      expect(session.messages('mom'), isEmpty);
      expect(await db.messages(oldScope, 'mom'), isEmpty);
      expect(await db.metadata('account:child'), isNull);
    },
  );
  test(
    'local expiry works offline and SDK-queued writes survive temporary auth failure',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _MemoryFirestore();
      final reads = _PersistenceReads('child', firestore);
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      addTearDown(session.dispose);
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.send('mom', 'Will expire');
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(
        firestore.documents.keys.where((path) => path.contains('/messages/')),
        hasLength(1),
      );
      expect(session.messages('mom'), hasLength(1));
      firestore.now += 8 * 86400000;
      reads.offlineConfig = true;
      await session.synchronize();
      expect(session.messages('mom'), isEmpty);
      reads.offlineConfig = false;
      await session.synchronize();
      final oldScope = session.scope!;
      await session.saveDraft('mom', 'Still typing');
      firestore.offlineWrites = true;
      await session.send('mom', 'Queued by Firestore');
      // The composer returns after local admission. Fresh remote admission
      // and SDK handoff can complete asynchronously.
      for (
        var attempt = 0;
        attempt < 100 && firestore.pendingWrites.isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(firestore.pendingWrites, hasLength(1));
      expect(session.messages('mom'), hasLength(1));
      reads.authUnavailable = true;
      await session.synchronize();
      expect(session.enabled, isFalse);
      expect(await db.draft(oldScope, 'mom'), 'Still typing');
      expect(
        firestore.documents.keys.where((path) => path.contains('/messages/')),
        hasLength(2),
      );
      reads.authUnavailable = false;
      await firestore.confirmPendingWrites();
      await session.synchronize();
      expect(session.enabled, isTrue);
      expect(await db.outbox(oldScope), isEmpty);
      expect(session.messages('mom').map((row) => row['text']), [
        'Queued by Firestore',
      ]);
      expect(await db.draft(oldScope, 'mom'), 'Still typing');
    },
  );
  test(
    'expired tickets remain outcome-unknown and deletion keeps only a minimal status marker',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.addTickets('scope', [
        {'id': 'one', 'token': 'ticket', 'expiresAt': 100},
      ]);
      await db.enqueue('scope', 'peer', {
        'text': 'Keep for explicit resend',
      }, 10);
      await db.purge('scope', 101);
      final operation = (await db.outbox('scope')).single;
      expect(operation.read<String>('error'), 'send-outcome-unknown');
      expect(
        operation.read<String>('payload'),
        contains('Keep for explicit resend'),
      );
      await db.purge('scope', 604800101);
      expect(await db.outbox('scope'), isEmpty);
      final marker = await db.metadata('outcome:scope:one');
      expect(marker?['state'], 'unknown');
      expect(jsonEncode(marker), isNot(contains('Keep for explicit resend')));
      expect(jsonEncode(marker), isNot(contains('ticket')));
      await db.clearScope('scope');
      expect(await db.metadata('outcome:scope:one'), isNull);
    },
  );
  test(
    'auth expiring during Firestore send and receipt flush preserves work for recovery',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _MemoryFirestore();
      final reads = _PersistenceReads('child', firestore);
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      addTearDown(session.dispose);
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      final currentScope = session.scope!;
      firestore.offlineWrites = true;
      await session.send('mom', 'Keep outgoing');
      expect(session.messages('mom').single['delivery'], 'pending');
      reads.authUnavailable = true;
      await session.synchronize();
      expect(session.enabled, isFalse);
      reads.authUnavailable = false;
      await firestore.confirmPendingWrites();
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(session.enabled, isTrue);
      expect(session.messages('mom').single['text'], 'Keep outgoing');

      final config = await reads.fetchConfiguration('child');
      final conversation = FirestoreFamilyChatReads.conversations(
        'child',
        config,
      )['mom']!;
      firestore.documents['families/f/chat/$conversation/messages/received'] = {
        'id': 'received',
        'text': 'Incoming',
        'kind': 'text',
        'conversationId': conversation,
        'senderUid': 'mom',
        'targetUid': 'child',
        'participants': {'child': 'e', 'mom': 'm'},
        'sequence': 2,
        'sentAt': firestore.now,
        'createdAt': firestore.now,
        'expiresAt': firestore.now + 86400000,
        'historyGeneration': 0,
        'receipts': {
          'child': {'deliveredAt': firestore.now, 'readAt': null},
        },
      };
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      firestore.transactionFailure = const CallableFailure('unavailable');
      expect(await session.markRead('mom'), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(await db.receipts(currentScope), hasLength(1));
      firestore.transactionFailure = null;
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(await db.receipts(currentScope), isEmpty);
    },
  );
  test(
    'clock rollback keeps verified Firestore history and saved drafts',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _MemoryFirestore();
      final reads = _PersistenceReads('child', firestore);
      var localNow = firestore.now;
      var session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(localNow),
      );
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.send('mom', 'Verified remotely');
      await Future<void>.delayed(Duration.zero);
      await session.synchronize();
      await session.saveDraft('mom', 'Still typing');
      final currentScope = session.scope!;
      session.dispose();
      localNow -= 60000;
      session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(localNow),
      );
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(session.messages('mom').single['text'], 'Verified remotely');
      expect(await db.draft(currentScope, 'mom'), 'Still typing');
      expect(session.enabled, isTrue);
      expect(session.draft('mom'), 'Still typing');
      session.dispose();
    },
  );
  test(
    'Firestore commit with lost acknowledgement recovers after database reopen without resending',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'family-chat-db-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/chat.sqlite');
      final firestore = _MemoryFirestore()
        ..afterCommitFailure = const CallableFailure('unavailable');
      final reads = _PersistenceReads('child', firestore);
      var db = FamilyChatDatabase(NativeDatabase(file));
      var session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.saveDraft('mom', 'Hello');
      await session.send('mom', 'Hello', composerDraft: 'Hello');
      expect(await db.draft(session.scope!, 'mom'), '');
      await Future<void>.delayed(Duration.zero);
      expect(
        firestore.documents.keys.where((path) => path.contains('/messages/')),
        hasLength(1),
      );
      expect(session.messages('mom').single['text'], 'Hello');
      expect(firestore.commitCount, 1);
      session.dispose();
      await db.close();
      firestore.afterCommitFailure = null;
      db = FamilyChatDatabase(NativeDatabase(file));
      session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(firestore.commitCount, 1);
      expect(session.messages('mom').single['text'], 'Hello');
      expect(await db.outbox(session.scope!), isEmpty);
      await session.invalidate();
      expect(await db.metadata('account:child'), isNull);
      expect(
        await db.messages(jsonEncode(['child', 'f', 'e']), 'mom'),
        isEmpty,
      );
      session.dispose();
      await db.close();
    },
  );

  test(
    'receipt upgrade survives an in-flight delivered ACK and account cleanup stays isolated',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final scope = jsonEncode(['a_b', 'family', 'epoch']);
      final other = jsonEncode(['axb', 'family', 'epoch']);
      await db.queueReceipt(scope, 'message', false);
      await db.queueReceipt(scope, 'message', true);
      await db.queueReceipt(scope, 'message', false);
      await db.completeReceipt(scope, 'message', false);
      expect((await db.receipts(scope)).single.read<int>('is_read'), 1);
      await db.saveDraft(scope, 'peer', 'secret one');
      await db.saveDraft(other, 'peer', 'secret two');
      await db.setMetadata('cursor:$scope:peer', {'value': 5});
      await db.setMetadata('cursor:$other:peer', {'value': 7});
      await db.clearAccount('a_b');
      expect(await db.draft(scope, 'peer'), '');
      expect(await db.draft(other, 'peer'), 'secret two');
      expect(await db.metadata('cursor:$other:peer'), {'value': 7});
    },
  );

  test(
    'offline reopen expires cached history using the local clock bound',
    () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _MemoryFirestore();
      final reads = _PersistenceReads('child', firestore);
      var session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      await session.start(foreground: true, chatVisible: true);
      session.focusConversation('mom');
      await session.send('mom', 'Expires');
      await Future<void>.delayed(Duration.zero);
      await session.synchronize();
      expect(session.messages('mom'), hasLength(1));
      session.dispose();
      firestore.now += 8 * 86400000;
      reads.offlineConfig = true;
      session = FamilyChatSession(
        uid: 'child',
        db: db,
        isCurrentAccount: () => true,
        chatReader: reads,
        clock: () => DateTime.fromMillisecondsSinceEpoch(firestore.now),
      );
      await session.start(foreground: true, chatVisible: true);
      expect(session.messages('mom'), isEmpty);
      session.dispose();
    },
  );
}
