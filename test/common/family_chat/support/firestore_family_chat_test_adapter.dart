import 'dart:async';
import 'dart:math' show max;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:flutter_test/flutter_test.dart';

import 'family_chat_test_api.dart';

/// A small in-memory Firestore SDK fake for family-chat widget tests.
///
/// Messages sent through the production SDK writer are committed to [documents]
/// and mirrored to [api.messages] so existing localization assertions can
/// continue checking the resulting wire payload.
class FamilyChatTestFirestoreStore extends Fake implements FirebaseFirestore {
  final documents = <String, Map<String, dynamic>>{};
  int _autoId = 0;
  int _sequence = 0;
  int commitCount = 0;
  int batchCount = 0;
  int writeCount = 0;
  int transactionCount = 0;
  final transactionWrites = <({String path, Map<Object, Object?> data})>[];
  FirebaseException? nextTransactionError;
  int Function()? sequenceFloor;
  void Function(Map<String, dynamic>)? onMessage;
  Completer<void>? commitGate;
  Completer<void>? commitEntered;
  Object? nextCommitError;
  int get now => DateTime.now().millisecondsSinceEpoch;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ChatCollection(this, path);

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _ChatDocument(this, path);

  @override
  WriteBatch batch() {
    batchCount++;
    return _ChatBatch(this);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final transaction = _ChatTransaction(this);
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
    final error = nextCommitError;
    nextCommitError = null;
    if (error != null) throw error;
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
        row['conversationId'] = write.path.split('/')[3];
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

/// Reads current-family rows from the Firestore fake, while exposing fixture
/// rows supplied through [api.messages] for tests that focus on localization.
class FamilyChatTestFirestoreReads extends Fake
    implements FirestoreFamilyChatReads {
  FamilyChatTestFirestoreReads(this.api, this.store);

  final FamilyChatTestApi api;
  final FamilyChatTestFirestoreStore store;
  final unreadByTarget = <String, bool?>{};
  final pageRequests = <Map<String, Object?>>[];
  final conversationSummaryOverrides = <String, Object?>{};
  bool failShortcutFetch = false;
  bool failConfiguration = false;
  int configurationRequests = 0;
  int messageStatesRequests = 0;
  int directWatchRequests = 0;
  int directWatchCancellations = 0;
  int inboxWatchRequests = 0;
  int inboxWatchCancellations = 0;
  String? Function()? currentUidOverride;
  Completer<void>? shortcutFetchEntered;
  Completer<void>? shortcutFetchGate;
  Completer<void>? conversationSummaryEntered;
  Completer<void>? conversationSummaryRelease;
  Completer<void>? conversationsEntered;
  Completer<void>? conversationsRelease;
  Completer<void>? messageStatesEntered;
  Completer<void>? messageStatesRelease;
  Completer<void>? pageEntered;
  Completer<void>? pageRelease;
  List<Map<String, dynamic>>? shortcuts;
  final directWatchControllers =
      <StreamController<List<Map<String, dynamic>>>>[];
  final inboxWatchControllers = <StreamController<String?>>[];

  void attach() {
    const otherUid = 'mom';
    final roster = <String>{api.uid, otherUid};
    store.documents['families/${api.familyId}'] = {
      'memberUids': roster.toList(),
    };
    store.documents['families/${api.familyId}/members/${api.uid}'] = {
      'displayName': api.caregiver ? 'Rodzic' : 'Dziecko',
    };
    for (final row in api.messages) {
      if (row['conversationId'] != 'family') {
        row.putIfAbsent(
          'participants',
          () => {api.uid: api.epoch, otherUid: 'p'},
        );
      }
    }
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
  String? Function() get currentUid => currentUidOverride ?? () => api.uid;

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async {
    configurationRequests++;
    if (failConfiguration) throw const CallableFailure('unavailable');
    return {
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
        'shortenings': <Object>[],
      },
      'members': [
        {
          'uid': uid,
          'role': api.caregiver ? 'managingCaregiver' : 'child',
          'displayName': api.caregiver ? 'Rodzic' : 'Dziecko Z',
          'epoch': api.epoch,
        },
        {
          'uid': 'mom',
          'role': api.caregiver ? 'child' : 'managingCaregiver',
          'displayName': api.caregiver ? 'Dziecko Z' : 'Ola',
          'epoch': 'p',
        },
        ...api.additionalMembers.map(
          (member) => {...member, 'epoch': member['epoch'] ?? 'd'},
        ),
      ],
    };
  }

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
    final requestRelease = conversationsRelease;
    if (requestRelease != null) {
      conversationsRelease = null;
      conversationsEntered?.complete();
      await requestRelease.future;
      if (!await allowRequest()) throw const CallableFailure('cancelled');
    }
    final release = conversationSummaryRelease;
    if (release != null) {
      conversationSummaryRelease = null;
      conversationSummaryEntered?.complete();
      await release.future;
      if (!await allowRequest()) throw const CallableFailure('cancelled');
    }
    return {
      'conversations': [
        for (final entry in unreadByTarget.entries)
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
      ...conversationSummaryOverrides,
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
  }) async {
    messageStatesRequests++;
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final release = messageStatesRelease;
    if (release != null) {
      messageStatesRelease = null;
      messageStatesEntered?.complete();
      await release.future;
      if (!await allowRequest()) throw const CallableFailure('cancelled');
    }
    return {
      'messages': [
        for (final row in [...api.messages, ...store.messageRows])
          if (ids.contains(row['id']) &&
              row['conversationId'] == conversationId)
            Map<String, dynamic>.of(row),
      ],
      'serverTime': store.now,
    };
  }

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async {
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final gate = shortcutFetchGate ?? api.shortcutFetchGate;
    if (gate != null) {
      final entered = shortcutFetchEntered ?? api.shortcutFetchEntered;
      if (entered?.isCompleted == false) entered!.complete();
      await gate.future;
    }
    if (failShortcutFetch || api.failShortcutFetch) {
      throw const CallableFailure('unavailable');
    }
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    return Map<String, dynamic>.from(api.shortcutState);
  }

  @override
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
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    final gate = orderOnly ? api.shortcutOrderGate : api.shortcutSaveGate;
    if (gate != null) await gate.future;
    if (!orderOnly && api.failShortcutSave) {
      throw const CallableFailure('unavailable');
    }
    final state = api.shortcutState;
    final revisionKey = orderOnly ? 'orderRevision' : 'revision';
    if (state[revisionKey] != expectedRevision) {
      throw const CallableFailure('rejected', rejectionCode: 'already-exists');
    }
    api.shortcutState = {
      ...state,
      if (orderOnly) 'order': values else 'items': values,
      revisionKey: expectedRevision + 1,
    };
    final response = api.shortcutResponseGate;
    if (!orderOnly && response != null) {
      api.shortcutResponseGate = null;
      api.shortcutCommitEntered?.complete();
      await response.future;
    }
    if (!orderOnly && api.failAfterShortcutCommit) {
      throw const CallableFailure('unavailable');
    }
    if (!await allowRequest()) throw const CallableFailure('cancelled');
    return {'ok': true};
  }

  @override
  Stream<List<Map<String, dynamic>>> watchDirectMessages({
    required String uid,
    required Map<String, dynamic> config,
    required int serverNow,
  }) {
    directWatchRequests++;
    final controller = StreamController<List<Map<String, dynamic>>>();
    directWatchControllers.add(controller);
    controller.onCancel = () => directWatchCancellations++;
    return controller.stream;
  }

  @override
  Stream<String?> watchInbox({
    required String uid,
    required String familyId,
    required String epoch,
  }) {
    inboxWatchRequests++;
    final controller = StreamController<String?>();
    inboxWatchControllers.add(controller);
    controller.onCancel = () => inboxWatchCancellations++;
    return controller.stream;
  }

  @override
  Stream<String> watchRoster({required String uid, required String familyId}) =>
      Stream.empty();
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ChatCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _ChatCollection(this.store, this.path);
  final FamilyChatTestFirestoreStore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _ChatDocument(store, '$path/${id ?? 'auto${++store._autoId}'}');
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ChatCollection(store, '${this.path}/$path');
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ChatDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _ChatDocument(this.store, this.path);
  final FamilyChatTestFirestoreStore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _ChatSnapshot(store.documents[path], id: id);
  @override
  FirebaseFirestore get firestore => store;
  @override
  CollectionReference<Map<String, dynamic>> get parent => _ChatCollection(
    store,
    path.split('/').take(path.split('/').length - 1).join('/'),
  );
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ChatCollection(store, '${this.path}/$path');
}

class _ChatBatch extends Fake implements WriteBatch {
  _ChatBatch(this.store);
  final FamilyChatTestFirestoreStore store;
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

class _ChatTransaction extends Fake implements Transaction {
  _ChatTransaction(this.store);
  final FamilyChatTestFirestoreStore store;
  final writes = <({String path, Map<Object, Object?> data, bool merge})>[];
  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> document,
  ) async => _ChatSnapshot<T>(store.documents[document.path] as T?);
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
    store.transactionCount++;
    final error = store.nextTransactionError;
    store.nextTransactionError = null;
    if (error != null) throw error;
    for (final write in writes) {
      store.transactionWrites.add((path: write.path, data: write.data));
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
class _ChatSnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _ChatSnapshot(this.value, {this.id = ''});
  final T? value;
  @override
  final String id;
  @override
  SnapshotMetadata get metadata => _ChatSnapshotMetadata();
  @override
  bool get exists => value != null;
  @override
  T? data() => value;
}

class _ChatSnapshotMetadata extends Fake implements SnapshotMetadata {
  @override
  bool get hasPendingWrites => false;
}
