import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/application/family_chat_runtime.dart';
import 'package:diabeatthis/features/family_chat/application/use_cases/confirm_family_treatment.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:diabeatthis/features/low_treatment/data/repositories/family_treatment_journal.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// Holds the durable history read inside allowRequest once armed.
class _GatedHistoryDb extends FamilyChatDatabase {
  _GatedHistoryDb() : super(NativeDatabase.memory());
  Completer<void>? historyEntered, historyRelease;
  int? confirmedGenerationFromAnotherConnection;
  @override
  Future<bool> historyAllows(String scope, int generation) async {
    final release = historyRelease;
    if (release != null) {
      historyRelease = null;
      historyEntered!.complete();
      await release.future;
    }
    final confirmed = confirmedGenerationFromAnotherConnection;
    if (confirmed != null && confirmed > generation) return false;
    return super.historyAllows(scope, generation);
  }
}

/// Small current-SDK fixture for scope admission. It intentionally models
/// only authoritative configuration and empty history pages.
class _ScopeReads extends Fake implements FirestoreFamilyChatReads {
  _ScopeReads(this.uid, [_AdmissionFirestore? fakeStore])
    : store = fakeStore ?? _AdmissionFirestore();

  final String uid;
  final _AdmissionFirestore store;
  String familyId = 'family1';
  String epoch = 'epoch1';
  CallableFailure? configurationFailure;
  Completer<void>? configurationEntered;
  Completer<void>? configurationRelease;
  Completer<void>? conversationsEntered;
  Completer<void>? conversationsRelease;

  @override
  String? Function() get currentUid =>
      () => uid;

  @override
  FirebaseFirestore get firestore => store;

  Map<String, dynamic> get _config => {
    'uid': uid,
    'familyId': familyId,
    'epoch': epoch,
    'serverTime': 100000,
    'historyGeneration': 0,
    'account': {'enabled': true, 'revision': 0, 'offGeneration': 0},
    'policy': {
      'enabled': true,
      'retention': 'week',
      'revision': 0,
      'offGeneration': 0,
      'shortenings': <Object>[],
    },
    'members': [
      {'uid': uid, 'role': 'child', 'displayName': 'Child', 'epoch': epoch},
      {
        'uid': 'mom',
        'role': 'managingCaregiver',
        'displayName': 'Caregiver',
        'epoch': 'mom-epoch',
      },
    ],
  };

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String requestedUid) async {
    final snapshot = Map<String, dynamic>.from(_config);
    final entered = configurationEntered;
    final release = configurationRelease;
    if (entered != null && release != null) {
      configurationEntered = null;
      entered.complete();
      await release.future;
    }
    final failure = configurationFailure;
    if (failure != null) throw failure;
    if (requestedUid != uid) throw const CallableFailure('unauthenticated');
    return snapshot;
  }

  @override
  Future<Map<String, dynamic>> fetchPage({
    required String uid,
    required Map<String, dynamic> config,
    required Map<String, Object?> request,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async => {
    'messages': <Map<String, dynamic>>[],
    'cursor': 0,
    'cursorId': null,
    'oldestCursor': null,
    'oldestCursorId': null,
    'hasMore': false,
    'serverTime': serverNow,
    'policy': config['policy'],
  };

  @override
  Future<Map<String, dynamic>> fetchConversations({
    required String uid,
    required Map<String, dynamic> config,
    required String after,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    final entered = conversationsEntered;
    final release = conversationsRelease;
    if (entered != null && release != null) {
      conversationsEntered = null;
      entered.complete();
      await release.future;
    }
    return {
      'conversations': <Map<String, dynamic>>[],
      'cursor': after,
      'hasMore': false,
      'historyGeneration': config['historyGeneration'],
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'serverTime': serverNow,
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
  }) async => {'messages': <Map<String, dynamic>>[]};

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async => {
    'items': <Object>[],
    'revision': 0,
    'order': <Object>[],
    'orderRevision': 0,
  };
}

/// Minimal SDK surface exercised by FirestoreFamilyChatWriter.send.
class _AdmissionFirestore extends Fake implements FirebaseFirestore {
  int batchCount = 0;
  int writeCount = 0;
  static int _nextId = 0;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _AdmissionCollection(path);

  @override
  WriteBatch batch() {
    batchCount++;
    return _AdmissionBatch(this);
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _AdmissionCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _AdmissionCollection(this.path);
  final String path;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? documentPath]) {
    final id = documentPath ?? 'allocated-${++_AdmissionFirestore._nextId}';
    return _AdmissionDocumentReference(id, '$path/$id');
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _AdmissionDocumentReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _AdmissionDocumentReference(this.id, this.path);
  @override
  final String id;
  @override
  final String path;
}

class _AdmissionBatch extends Fake implements WriteBatch {
  _AdmissionBatch(this.store);
  final _AdmissionFirestore store;

  @override
  void set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    store.writeCount++;
  }

  @override
  Future<void> commit() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('A1: Scope Change & Fresh Admission for Same UID', () {
    test(
      'changed family for same UID synchronously hides old session and fences held HTTP',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final reads = _ScopeReads('child');
        final runtime = FamilyChatRuntime(db, chatReader: reads)
          ..setForeground(false);
        addTearDown(runtime.dispose);

        final scope1 = jsonEncode(['child', 'family1', 'epoch1']);

        await runtime.update('child', true, scope: scope1);
        final session1 = runtime.session;
        expect(session1, isNotNull);
        expect(session1!.scope, scope1);

        await db.saveMessage(scope1, 'mom', {
          'id': 'm1',
          'senderUid': 'mom',
          'text': 'Old family message',
          'sequence': 1,
        });

        reads
          ..conversationsEntered = Completer<void>()
          ..conversationsRelease = Completer<void>();
        final oldSync = session1.synchronize();
        try {
          await reads.conversationsEntered!.future;

          final scope2 = jsonEncode(['child', 'family2', 'epoch1']);

          final updateFuture = runtime.update('child', true, scope: scope2);

          // Synchronously hidden before any await.
          expect(runtime.session, isNull);
          expect(session1.isInvalidated, isTrue);
          expect(session1.scope, isNull);

          reads.familyId = 'family2';
          reads.conversationsRelease!.complete();
          await oldSync;
          await updateFuture;

          // The old SDK read is discarded after the scope transition.
          final session2 = runtime.session;
          expect(session2, isNotNull);
          expect(session2!.scope, scope2);
          expect(session2.messages('mom'), isEmpty);
          expect(await db.messages(scope2, 'mom'), isEmpty);
        } finally {
          if (!reads.conversationsRelease!.isCompleted) {
            reads.conversationsRelease!.complete();
          }
        }
      },
    );

    test(
      'authoritative fresh getConfig for another scope invalidates and aborts sync',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final reads = _ScopeReads('child')
          ..familyId = 'A'
          ..epoch = 'e';
        final runtime = FamilyChatRuntime(db, chatReader: reads)
          ..setForeground(false);
        addTearDown(runtime.dispose);
        final scopeA = jsonEncode(['child', 'A', 'e']);

        await runtime.update('child', true, scope: scopeA);
        final session = runtime.session!;
        // Runs before runtime.dispose and db.close (LIFO): drain the
        // session's idempotent invalidation cleanup.
        addTearDown(session.invalidate);
        expect(session.scope, scopeA);
        expect(session.enabled, isTrue);

        // Server already moved the account to B; settings have not yet.
        reads.familyId = 'B';
        await session.synchronize();

        expect(session.isInvalidated, isTrue);
        expect(session.scope, isNull);
        expect(session.enabled, isFalse);
        expect(session.threads, isEmpty);
        expect(session.messages('mom'), isEmpty);

        // Further sync attempts on the stale session do nothing.
        await session.synchronize();
        expect(session.scope, isNull);
      },
    );

    test(
      'changed epoch for same UID synchronously invalidates old scope and ignores stale cache',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final reads = _ScopeReads('child')
          ..familyId = 'family1'
          ..epoch = 'epoch1';
        final runtime = FamilyChatRuntime(db, chatReader: reads)
          ..setForeground(false);
        addTearDown(runtime.dispose);

        final scope1 = jsonEncode(['child', 'family1', 'epoch1']);

        await runtime.update('child', true, scope: scope1);
        final session1 = runtime.session!;
        expect(session1.scope, scope1);
        await session1.saveDraft('mom', 'Draft in epoch 1');
        expect(await db.draft(scope1, 'mom'), 'Draft in epoch 1');

        final scope2 = jsonEncode(['child', 'family1', 'epoch2']);
        reads
          ..epoch = 'epoch2'
          ..configurationFailure = const CallableFailure('unavailable');

        final updateFuture = runtime.update('child', true, scope: scope2);
        expect(runtime.session, isNull);
        expect(session1.isInvalidated, isTrue);
        await updateFuture;

        final offlineSession = FamilyChatSession(
          uid: 'child',
          db: db,
          chatReader: reads,
          expectedScope: scope2,
          isCurrentAccount: () => true,
        );
        addTearDown(offlineSession.dispose);
        await offlineSession.start();
        expect(offlineSession.scope, isNull);
        expect(offlineSession.threads, isEmpty);
        expect(offlineSession.draft('mom'), isEmpty);

        reads.configurationFailure = null;
        await offlineSession.synchronize();
        expect(offlineSession.scope, scope2);
        expect(offlineSession.draft('mom'), isEmpty);
      },
    );

    test('confirmed missing membership clears old scope and cache', () async {
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final reads = _ScopeReads('child');
      final runtime = FamilyChatRuntime(db, chatReader: reads)
        ..setForeground(false);
      addTearDown(runtime.dispose);
      final scope = jsonEncode(['child', 'family1', 'epoch1']);
      await runtime.update('child', true, scope: scope);
      final session = runtime.session!;
      await session.saveDraft('mom', 'old-scope draft');
      expect(await db.draft(scope, 'mom'), 'old-scope draft');

      reads.configurationFailure = const CallableFailure(
        'permission-denied',
        rejectionCode: 'permission-denied',
      );
      await session.synchronize();

      expect(session.scope, isNull);
      expect(session.isInvalidated, isFalse);
      expect(await db.metadata('account:child'), isNull);
      expect(await db.draft(scope, 'mom'), isEmpty);
    });

    test(
      'transport failure does not imply confirmed membership loss',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final reads = _ScopeReads('child');
        final runtime = FamilyChatRuntime(db, chatReader: reads)
          ..setForeground(false);
        addTearDown(runtime.dispose);
        final scope = jsonEncode(['child', 'family1', 'epoch1']);
        await runtime.update('child', true, scope: scope);
        final session = runtime.session!;
        await session.saveDraft('mom', 'keep during transport failure');

        reads.configurationFailure = const CallableFailure('unavailable');
        await session.synchronize();

        expect(session.scope, scope);
        expect(session.isInvalidated, isFalse);
        expect(await db.metadata('account:child'), isNotNull);
        expect(await db.draft(scope, 'mom'), 'keep during transport failure');
      },
    );

    test(
      'reconcileConfirmedScope invalidates active session on mismatch only',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final scope1 = jsonEncode(['child', 'fam1', 'ep1']);
        final reads = _ScopeReads('child')
          ..familyId = 'fam1'
          ..epoch = 'ep1';
        final session = FamilyChatSession(
          uid: 'child',
          db: db,
          chatReader: reads,
          expectedScope: scope1,
          isCurrentAccount: () => true,
        );
        addTearDown(session.dispose);
        // Runs first (LIFO): drain the idempotent invalidation cleanup
        // before the database closes.
        addTearDown(session.invalidate);
        await session.start();
        expect(session.scope, scope1);

        session.reconcileConfirmedScope({
          'uid': 'child',
          'familyId': 'fam1',
          'epoch': 'ep1',
        });
        expect(session.isInvalidated, isFalse);

        session.reconcileConfirmedScope({
          'uid': 'child',
          'familyId': 'fam2',
          'epoch': 'ep1',
        });
        expect(session.isInvalidated, isTrue);
        expect(session.scope, isNull);
      },
    );

    test(
      'coldstart held old getConfig -> fresh known new scope -> release old response; repeat same known scope does not reset',
      () async {
        final db = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final reads = _ScopeReads('child')
          ..familyId = 'old-family'
          ..epoch = 'old-epoch'
          ..configurationEntered = Completer<void>()
          ..configurationRelease = Completer<void>();
        final runtime = FamilyChatRuntime(db, chatReader: reads)
          ..setForeground(false);
        addTearDown(runtime.dispose);

        final coldStart = runtime.update('child', true);
        try {
          await reads.configurationEntered!.future;
          final oldSession = runtime.session;
          expect(oldSession, isNotNull);
          expect(oldSession!.expectedScope, isNull);
          expect(oldSession.scope, isNull);

          final newScope = jsonEncode(['child', 'new-family', 'new-epoch']);
          reads
            ..familyId = 'new-family'
            ..epoch = 'new-epoch';
          final freshScopeUpdate = runtime.update(
            'child',
            true,
            scope: newScope,
          );
          expect(runtime.session, isNull);
          expect(oldSession.isInvalidated, isTrue);

          reads.configurationRelease!.complete();
          await coldStart;
          await freshScopeUpdate;
          // The held old-scope response was never admitted.
          expect(oldSession.scope, isNull);
          final newSession = runtime.session;
          expect(newSession, isNotNull);
          expect(newSession!.expectedScope, newScope);
          expect(newSession.scope, newScope);

          final sameScopeUpdate = runtime.update(
            'child',
            true,
            scope: newScope,
          );
          expect(runtime.session, same(newSession));
          await sameScopeUpdate;
          // A later non-fresh (unknown scope) settings pass must not reset.
          await runtime.update('child', true);
          expect(runtime.session, same(newSession));
          expect(newSession.isInvalidated, isFalse);
        } finally {
          if (!reads.configurationRelease!.isCompleted) {
            reads.configurationRelease!.complete();
          }
        }
      },
    );
  });

  group('A1: SDK write admission is rechecked before staging', () {
    final scope = jsonEncode(['child', 'f', 'e']);

    // The composer returns after local queue admission; remote admission and
    // SDK handoff are intentionally asynchronous. Wait for a staged write or
    // a terminal local rejection in both positive and negative assertions.
    Future<void> awaitHandoff(
      _AdmissionFirestore firestore,
      FamilyChatSession session,
    ) async {
      for (
        var attempt = 0;
        attempt < 1000 &&
            firestore.batchCount == 0 &&
            session
                .messages('mom')
                .any((message) => message['delivery'] == 'pending');
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        firestore.batchCount != 0 ||
            !session
                .messages('mom')
                .any((message) => message['delivery'] == 'pending'),
        isTrue,
        reason: 'SDK handoff did not settle',
      );
    }

    // Pauses the real SDK write at the durable history admission boundary,
    // then changes local authority before the final guard recheck.
    Future<_AdmissionFirestore> heldSend(
      Future<void> Function(_GatedHistoryDb db, FamilyChatSession session)
      whileHeld, {
      FamilyChatDatabase? database,
    }) async {
      final db = (database as _GatedHistoryDb?) ?? _GatedHistoryDb();
      addTearDown(db.close);
      final firestore = _AdmissionFirestore();
      final reads = _ScopeReads('child', firestore)
        ..familyId = 'f'
        ..epoch = 'e';
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        chatReader: reads,
        expectedScope: scope,
        isCurrentAccount: () => true,
      );
      addTearDown(session.dispose);
      await session.start();
      expect(session.scope, scope);
      expect(session.serverVerified, isTrue);

      final entered = Completer<void>();
      final release = Completer<void>();
      db
        ..historyEntered = entered
        ..historyRelease = release;
      try {
        final send = session.send('mom', 'Hello mom').catchError((Object _) {});
        await entered.future.timeout(const Duration(seconds: 5));
        await whileHeld(db, session);
        release.complete();
        await send;
        await awaitHandoff(firestore, session);
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        db.historyRelease = null;
      }
      return firestore;
    }

    test('unchanged admission stages one Firestore message batch', () async {
      final firestore = await heldSend((_, _) async {});
      expect(firestore.batchCount, 1);
      expect(firestore.writeCount, 1);
    });

    test('OFF then ON during fresh remote admission stages no write', () async {
      final db = _GatedHistoryDb();
      addTearDown(db.close);
      final firestore = _AdmissionFirestore();
      final reads = _ScopeReads('child', firestore)
        ..familyId = 'f'
        ..epoch = 'e';
      Completer<void>? entered, release;
      final session = FamilyChatSession(
        uid: 'child',
        db: db,
        chatReader: reads,
        expectedScope: scope,
        isCurrentAccount: () => true,
        deviceAdmission: (_) async {
          if (release != null) {
            entered!.complete();
            await release!.future;
          }
          return true;
        },
      );
      addTearDown(session.dispose);
      await session.start();
      entered = Completer<void>();
      release = Completer<void>();
      try {
        await session.send('mom', 'Hello mom');
        await entered.future.timeout(const Duration(seconds: 5));
        final token = await db.fence.revokeAccount('child');
        await db.fence.clearAccountRevocation('child', token);
        final version = (await db.fence.read())['version'] as String;
        expect(
          await db.fence.activate(version, 'child', scope, 'other'),
          isTrue,
        );
        release.complete();
        await awaitHandoff(firestore, session);
        expect(firestore.batchCount, 0);
        expect(firestore.writeCount, 0);
      } finally {
        if (!release.isCompleted) release.complete();
      }
    });

    test('local OFF during admission stages no Firestore write', () async {
      final firestore = await heldSend((db, _) async {
        await db.fence.revokeAccount('child');
      });
      expect(firestore.batchCount, 0);
      expect(firestore.writeCount, 0);
    });

    test(
      'OFF then ON with a new stamp before release stages no write',
      () async {
        final firestore = await heldSend((db, _) async {
          final token = await db.fence.revokeAccount('child');
          await db.fence.clearAccountRevocation('child', token);
          final version = (await db.fence.read())['version'] as String;
          expect(
            await db.fence.activate(version, 'child', scope, 'other'),
            true,
          );
        });
        expect(firestore.batchCount, 0);
        expect(firestore.writeCount, 0);
      },
    );

    test(
      'history clear confirmed from another connection blocks old gesture',
      () async {
        final firestore = await heldSend((db, session) async {
          // Model a second connection advancing the confirmed generation
          // while this send is paused at the SDK admission boundary.
          db.confirmedGenerationFromAnotherConnection = 1;
          expect(await db.historyAllows(scope, 0), false);
          expect(session.scope, scope);
        });
        expect(firestore.batchCount, 0);
        expect(firestore.writeCount, 0);
      },
    );

    test(
      'scope invalidation during admission is caught before Firestore staging',
      () async {
        final db = _GatedHistoryDb();
        Future<void>? invalidation;
        try {
          final firestore = await heldSend((_, session) async {
            invalidation = session.invalidate(preserveHistory: true);
          }, database: db);
          await invalidation;
          expect(firestore.batchCount, 0);
          expect(firestore.writeCount, 0);
        } finally {
          db.historyRelease = null;
        }
      },
    );

    test(
      'same-UID OFF->ON during the held history admission stages no write',
      () async {
        final db = _GatedHistoryDb();
        try {
          final firestore = await heldSend((db, session) async {
            // Another actor latches OFF and re-admits the same UID with a new
            // stamp via the independent fence (no writer lock, no deadlock).
            // Session memory (generation/stamp) is untouched.
            final token = await db.fence.revokeAccount('child');
            expect(await db.fence.clearAccountRevocation('child', token), true);
            final version = (await db.fence.read())['version'] as String;
            expect(
              await db.fence.activate(version, 'child', scope, 'other-actor'),
              true,
            );
            expect(session.isInvalidated, isFalse);
          }, database: db);
          expect(firestore.batchCount, 0);
          expect(firestore.writeCount, 0);
        } finally {
          db.historyRelease = null;
        }
      },
    );
  });

  group('Treatment recovery boundary', () {
    test(
      'recovery preserves an already saved legacy meal without sending a legacy request',
      () async {
        final medical = DatabaseImpl(NativeDatabase.memory());
        addTearDown(medical.close);
        final journal = FamilyTreatmentJournal(medical);

        final chatDb = FamilyChatDatabase(NativeDatabase.memory());
        addTearDown(chatDb.close);

        final operation = await journal.prepare(
          uid: 'child',
          familyId: 'fam',
          messageId: 'msg-clinical-1',
          installationId: 'inst-1',
          proof: 'proof-123',
        );
        await medical.customStatement(
          'UPDATE family_treatment_journal SET meal_id=42,applied_at=1000 WHERE claim_id=?',
          [operation.claimId],
        );

        await chatDb.fence.revokeAccount('child');
        expect(await chatDb.fence.accountRevocation('child'), isNotNull);

        await recoverFamilyTreatmentAcknowledgements(
          journal: journal,
          currentUid: () => 'child',
        );

        final saved = await journal.get(operation.claimId, 'child');
        expect(saved!.mealId, 42);
        expect(saved.acknowledged, isFalse);
        expect(await journal.pendingAcknowledgements('child'), hasLength(1));
      },
    );
  });
}
