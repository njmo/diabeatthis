import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:diabeatthis/common/backend/authenticated_callable_transport.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/features/family_chat/application/family_treatment_consumption_recovery.dart';
import 'package:diabeatthis/features/family_chat/application/use_cases/confirm_family_treatment.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/domain/family_treatment_authorization.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/domain/family_request_database.dart';
import 'package:diabeatthis/features/low_treatment/data/repositories/family_treatment_journal.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _RequestDatabase extends Fake implements FamilyRequestDatabase {
  static const requestId = 'treatment_test_0001';
  String? reservation;
  int reserves = 0;
  int finishes = 0;
  int leaseMilliseconds = 60000;
  double expectedQuantity = 2;
  bool offline = true;
  bool reserveOffline = false;
  Future<void> Function()? beforeReserveReturns;
  Future<void> Function()? beforeFinishReturns;
  void Function(FamilyRequestChatDelivery)? verifyAuthorization;
  final unavailableRequests = <String>{};
  String expectedRequestId = requestId;

  @override
  Future<
    ({TreatmentRequestDetails details, DateTime startedAt, DateTime expiresAt})
  >
  reserveTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
    required FamilyRequestChatDelivery authorization,
  }) async {
    reserves++;
    reservation = operationId;
    expect(address.familyId, 'family');
    expect(quantity, expectedQuantity);
    if (reserveOffline || unavailableRequests.contains(address.requestId)) {
      throw StateError('Request temporarily unavailable');
    }
    expect(address.requestId, expectedRequestId);
    verifyAuthorization?.call(authorization);
    await beforeReserveReturns?.call();
    return (
      details: const TreatmentRequestDetails(
        foodName: 'Frozen product',
        quantity: 1,
        unit: 'portion',
        carbohydrates: 4,
      ),
      startedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(1000 + leaseMilliseconds),
    );
  }

  @override
  Future<void> finishTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
  }) async {
    expect(operationId, reservation);
    expect(quantity, expectedQuantity);
    finishes++;
    if (offline) throw StateError('Offline');
    await beforeFinishReturns?.call();
  }
}

class _PaginatedAcknowledgements extends Fake implements FamilyRequestDatabase {
  final attempted = <String>[];

  @override
  Future<void> finishTreatment(
    FamilyRequestAddress address, {
    required String operationId,
    required double quantity,
  }) async {
    expect(address.familyId, 'family');
    expect(quantity, 2);
    attempted.add(address.requestId);
    if (address.requestId != 'acknowledgement_20') {
      throw StateError('Request can no longer be finalized');
    }
  }
}

void main() {
  late DatabaseImpl medical;
  late FamilyChatDatabase chat;
  late FamilyTreatmentJournal journal;
  late ConfirmFamilyTreatment executor;
  String? uid;
  late bool patient;
  late int saves;
  Future<void> Function()? beforeClinical;
  FamilyTreatmentAuthorization? observedAuthorization;
  setUp(() async {
    medical = DatabaseImpl(NativeDatabase.memory());
    chat = FamilyChatDatabase(NativeDatabase.memory());
    journal = FamilyTreatmentJournal(medical);
    uid = 'child';
    patient = true;
    saves = 0;
    beforeClinical = null;
    observedAuthorization = (
      epoch: 'epoch',
      accountOffGeneration: 0,
      familyOffGeneration: 0,
    );
    await chat.activateChat(
      'child',
      jsonEncode(['child', 'family', 'epoch']),
      'stamp',
    );
    executor = ConfirmFamilyTreatment(
      chatDb: chat,
      journal: journal,
      currentUid: () => uid,
      observedAuthorization: () => observedAuthorization,
      clinicalAuthorized: (_) async {
        await beforeClinical?.call();
        return patient;
      },
      save: (snapshot, confirmedAt) async {
        expect(snapshot['foodName'], 'Frozen product');
        expect(snapshot['carbs'], (snapshot['quantity'] as num) * 4);
        saves++;
        await medical.customStatement(
          "INSERT INTO meal(name,planned_at,status,purpose) VALUES('record',1000,'confirmed','lowTreatment')",
        );
        return (await medical
                .customSelect('SELECT last_insert_rowid() AS id')
                .getSingle())
            .read<int>('id');
      },
    );
  });
  tearDown(() async {
    await chat.close();
    await medical.close();
  });

  const sdkMessageId = 'request_${_RequestDatabase.requestId}';
  ConfirmFamilyTreatment sdkExecutor(_RequestDatabase database) =>
      ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: executor.clinicalAuthorized,
        save: executor.save,
        observedAuthorization: () => observedAuthorization,
        requestDatabase: database,
      );

  test('SDK request saves once and retries only its acknowledgement', () async {
    final database = _RequestDatabase();
    final sdk = ConfirmFamilyTreatment(
      chatDb: chat,
      journal: journal,
      currentUid: () => uid,
      clinicalAuthorized: executor.clinicalAuthorized,
      save: executor.save,
      observedAuthorization: () => observedAuthorization,
      requestDatabase: database,
    );
    const messageId = 'request_${_RequestDatabase.requestId}';
    final first = await sdk.confirm(messageId, actualQuantity: 2);
    expect(first.mealId, isNotNull);
    expect(first.acknowledged, false);
    database.offline = false;
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      currentUid: () => uid,
      requestDatabase: database,
    );
    expect((await sdk.lookup(messageId))?.acknowledged, true);
    expect(database.reserves, 1);
    expect(saves, 1);
  });

  test(
    'revoking access during a Firestore reservation prevents a local save',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final database = _RequestDatabase()
        ..beforeReserveReturns = () async {
          entered.complete();
          await release.future;
        };
      final sdk = ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: executor.clinicalAuthorized,
        save: executor.save,
        observedAuthorization: () => observedAuthorization,
        requestDatabase: database,
      );
      final confirmation = sdk.confirm(
        'request_${_RequestDatabase.requestId}',
        actualQuantity: 2,
      );
      final result = expectLater(confirmation, throwsStateError);
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        await chat.fence.revokeAccount('child');
      } finally {
        release.complete();
      }
      await result;
      expect(saves, 0);
      expect(await medical.select(medical.meal).get(), isEmpty);
    },
  );

  test(
    'an explicit confirmation saves once, duplicate callbacks reuse the journal',
    () async {
      final database = _RequestDatabase()..offline = false;
      final sdk = sdkExecutor(database);
      final first = await sdk.confirm(sdkMessageId, actualQuantity: 2);
      final second = await sdk.confirm(sdkMessageId, actualQuantity: 2);
      expect(first, second);
      expect(first.acknowledged, true);
      expect(saves, 1);
      expect(database.reserves, 1);
      expect(database.finishes, 1);
      expect(await medical.select(medical.meal).get(), hasLength(1));
    },
  );
  test(
    'a retired chat message ID cannot reserve a treatment request',
    () async {
      await chat.customStatement('DELETE FROM chat_messages');
      final database = _RequestDatabase();
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm('message', actualQuantity: 2),
        throwsArgumentError,
      );
      expect(database.reserves, 0);
      expect(saves, 0);
    },
  );
  test(
    'clearing history after an issued lease does not lose its clinical ACK',
    () async {
      final database = _RequestDatabase()
        ..offline = false
        ..beforeReserveReturns = () async {
          await chat.beginHistoryClear(
            jsonEncode(['child', 'family', 'epoch']),
            0,
            'clear',
          );
        };
      final result = await sdkExecutor(
        database,
      ).confirm(sdkMessageId, actualQuantity: 2);
      expect(result.acknowledged, true);
      expect(saves, 1);
      expect(database.reserves, 1);
      expect(database.finishes, 1);
    },
  );
  test(
    'one automatic worker stops before the clinical save when OFF completes during a held reservation',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      final priorAttempts = database.reserves;
      final entered = Completer<void>(), release = Completer<void>();
      database.beforeReserveReturns = () async {
        entered.complete();
        await release.future;
      };
      var admitted = true;
      final worker = FamilyTreatmentConsumptionWorker(
        ready: () => admitted,
        recover: () => recoverFamilyTreatmentConsumptions(
          executor: sdk,
          admitted: () => admitted,
        ),
      );
      addTearDown(worker.dispose);
      final pending = worker.pump();
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        for (var index = 0; index < 100; index++) {
          unawaited(worker.pump());
        }
        admitted = false;
        await chat.fence.revokeAccount('child');
        await journal.cancelUnapplied('child');
      } finally {
        release.complete();
      }
      await pending;
      expect(saves, 0);
      expect(database.reserves, priorAttempts + 1);
      expect(database.finishes, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        true,
      );
    },
  );

  test(
    'UID change during automatic SDK reservation prevents save and acknowledgement',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      final entered = Completer<void>(), release = Completer<void>();
      database.beforeReserveReturns = () async {
        entered.complete();
        await release.future;
      };
      final pending = recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => uid == 'child',
      );
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        uid = 'other';
      } finally {
        release.complete();
      }
      await pending;
      expect(saves, 0);
      expect(database.finishes, 0);
    },
  );

  test(
    'manual and automatic retries share the existing medical transaction and save only once',
    () async {
      final database = _RequestDatabase()
        ..reserveOffline = true
        ..offline = false;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      await Future.wait([
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        recoverFamilyTreatmentConsumptions(executor: sdk, admitted: () => true),
      ]);
      expect(saves, 1);
      expect((await sdk.lookup(sdkMessageId))?.acknowledged, true);
      expect(await medical.select(medical.meal).get(), hasLength(1));
    },
  );

  test(
    'background during a held reservation defers saving until foreground resumes',
    () async {
      final database = _RequestDatabase()
        ..reserveOffline = true
        ..offline = false;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      final entered = Completer<void>(), release = Completer<void>();
      database.beforeReserveReturns = () async {
        entered.complete();
        await release.future;
      };
      var foreground = true, elapsed = 0;
      final worker = FamilyTreatmentConsumptionWorker(
        ready: () => foreground,
        elapsedMilliseconds: () => elapsed,
        recover: () => recoverFamilyTreatmentConsumptions(
          executor: sdk,
          admitted: () => foreground,
        ),
      );
      addTearDown(worker.dispose);
      final pending = worker.pump();
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        foreground = false;
      } finally {
        release.complete();
      }
      await pending;
      expect(
        (await chat.activeChat())['enabled'],
        true,
      ); // No OFF/fence transition.
      expect(saves, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        false,
      );
      foreground = true;
      elapsed = 30000;
      database.beforeReserveReturns = null;
      await worker.pump();
      expect(saves, 1);
      expect(database.finishes, 1);
    },
  );

  test(
    'automatic foreground loss inside the clinical writer rolls back its tentative meal',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      await expectLater(
        sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      var foreground = true;
      final original = executor;
      executor = ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: original.clinicalAuthorized,
        requestDatabase: database,
        save: (snapshot, confirmedAt) async {
          final meal = await original.save(snapshot, confirmedAt);
          foreground = false;
          return meal;
        },
      );
      await recoverFamilyTreatmentConsumptions(
        executor: executor,
        admitted: () => foreground,
      );
      expect(await medical.select(medical.meal).get(), isEmpty);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.mealId,
        isNull,
      );
    },
  );

  test(
    'recovery cancels a closed SDK request and does not reserve it again',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database
        ..reserveOffline = false
        ..beforeReserveReturns = () async =>
            throw const TreatmentRequestClosed();
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        true,
      );
      final reserves = database.reserves;
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(database.reserves, reserves);
    },
  );

  test('recovery cannot invent or authorize a missing intent', () async {
    final database = _RequestDatabase();
    final sdk = sdkExecutor(database);
    observedAuthorization = (
      epoch: 'epoch',
      accountOffGeneration: 0,
      familyOffGeneration: 0,
    );
    await expectLater(
      sdk.confirm(sdkMessageId, recovery: true),
      throwsA(isA<CallableFailure>()),
    );
    expect(database.reserves, 0);
    expect(await journal.find('child', 'family', sdkMessageId), isNull);
    expect(saves, 0);
  });

  test(
    'automatic recovery replays a durable explicit offline quantity once without new UI consent',
    () async {
      final database = _RequestDatabase()
        ..expectedQuantity = 1.5
        ..reserveOffline = true
        ..offline = false;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 1.5),
        throwsStateError,
      );
      final before = await journal.find('child', 'family', sdkMessageId);
      expect(before!.mealId, isNull);
      database.reserveOffline = false;
      observedAuthorization =
          null; // A restarted executor has no displayed UI action.
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      final after = await journal.find('child', 'family', sdkMessageId);
      expect(saves, 1);
      expect(after!.mealId, isNotNull);
      expect(after.proof, before.proof);
      expect(after.confirmedAt, before.confirmedAt);
      expect(after.actualQuantity, 1.5);
    },
  );

  test(
    'automatic recovery never creates an intent just from entering the chat',
    () async {
      final database = _RequestDatabase();
      await recoverFamilyTreatmentConsumptions(
        executor: sdkExecutor(database),
        admitted: () => true,
      );
      expect(database.reserves, 0);
      expect(saves, 0);
      expect(await journal.find('child', 'family', sdkMessageId), isNull);
    },
  );

  test(
    'automatic replay after closing and reopening the clinical SQLite database preserves proof and amount',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'family-consumption-restart-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/clinical.sqlite');
      final save = executor.save;
      final clinicalAuthorized = executor.clinicalAuthorized;
      final database = _RequestDatabase()
        ..reserveOffline = true
        ..offline = false
        ..expectedQuantity = 1.5;
      Future<void> reopen() async {
        await medical.close();
        medical = DatabaseImpl(NativeDatabase(file));
        journal = FamilyTreatmentJournal(medical);
        executor = ConfirmFamilyTreatment(
          chatDb: chat,
          journal: journal,
          currentUid: () => uid,
          clinicalAuthorized: clinicalAuthorized,
          save: save,
          requestDatabase: database,
        );
      }

      await reopen();
      await expectLater(
        executor.confirm(
          sdkMessageId,
          actualQuantity: 1.5,
          acceptedAuthorization: observedAuthorization,
        ),
        throwsStateError,
      );
      final before = await journal.find('child', 'family', sdkMessageId);
      database.reserveOffline = false;
      await reopen();
      await recoverFamilyTreatmentConsumptions(
        executor: executor,
        admitted: () => true,
      );
      final after = await journal.find('child', 'family', sdkMessageId);
      expect(after!.proof, before!.proof);
      expect(after.actualQuantity, 1.5);
      expect(after.confirmedAt, before.confirmedAt);
      expect(after.mealId, isNotNull);
      expect(saves, 1);
    },
  );

  test(
    'a temporary reservation failure keeps the exact intention retryable',
    () async {
      final database = _RequestDatabase()
        ..reserveOffline = true
        ..offline = false;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        false,
      );
      database.reserveOffline = false;
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 1);
    },
  );

  test(
    'persisted fair order reaches a newer consent behind twenty inaccessible requests',
    () async {
      String requestId(int index) =>
          'recovery_queue_${index.toString().padLeft(2, '0')}';
      final database = _RequestDatabase()
        ..expectedRequestId = requestId(20)
        ..offline = false;
      final sdk = sdkExecutor(database);
      final installation = await chat.fence.nextRegistration();
      for (var index = 0; index < 21; index++) {
        final id = requestId(index);
        await journal.prepare(
          uid: 'child',
          familyId: 'family',
          messageId: 'request_$id',
          installationId: installation['installationId'] as String,
          proof: 'proof-$index',
          confirmedAt: 1000 + index,
          actualQuantity: 2,
          authorization: observedAuthorization,
        );
        if (index < 20) database.unavailableRequests.add(id);
      }
      for (var index = 0; index < 4; index++) {
        await recoverFamilyTreatmentConsumptions(
          executor: sdk,
          admitted: () => true,
        );
        expect(saves, 0);
      }
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 1);
      expect(
        (await journal.find(
          'child',
          'family',
          'request_${requestId(20)}',
        ))!.mealId,
        isNotNull,
      );
    },
  );

  test(
    'OFF to ON invalidates pending automatic consumption while committed ACK remains separate',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      await chat.deactivateChat();
      await journal.cancelUnapplied('child');
      await chat.activateChat(
        'child',
        jsonEncode(['child', 'family', 'epoch']),
        'new-stamp',
      );
      database.reserveOffline = false;
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        true,
      );
      expect(database.reserves, 1);
    },
  );

  test(
    'automatic recovery captures guard stamp and refuses a replacement scope during patient verification',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      database.reserveOffline = false;
      beforeClinical = () async {
        beforeClinical = null;
        await chat.activateChat(
          'child',
          jsonEncode(['child', 'new-family', 'new-epoch']),
          'new-stamp',
        );
      };
      final reserves = database.reserves;
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(database.reserves, reserves);
      expect(saves, 0);
    },
  );
  test(
    'legacy unversioned intent remains blocked without rewriting consent',
    () async {
      final database = _RequestDatabase();
      final sdk = sdkExecutor(database);
      final installation = await chat.fence.nextRegistration();
      await journal.prepare(
        uid: 'child',
        familyId: 'family',
        messageId: sdkMessageId,
        installationId: installation['installationId'] as String,
        proof: 'proof',
        actualQuantity: 2,
      );
      observedAuthorization = (
        epoch: 'epoch',
        accountOffGeneration: 0,
        familyOffGeneration: 0,
      );
      await expectLater(
        sdk.confirm(sdkMessageId, recovery: true, actualQuantity: 2),
        throwsA(isA<CallableFailure>()),
      );
      expect(database.reserves, 0);
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.authorization,
        isNull,
      );
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsA(isA<CallableFailure>()),
      );
      expect(database.reserves, 0);
      expect(saves, 0);
    },
  );
  test(
    'a tap before an in-flight OFF→ON cannot bind the newer consent',
    () async {
      final entered = Completer<void>(), gate = Completer<void>();
      final database = _RequestDatabase();
      beforeClinical = () {
        entered.complete();
        return gate.future;
      };
      final confirmation = expectLater(
        sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        await chat.deactivateChat();
        await chat.activateChat(
          'child',
          jsonEncode(['child', 'family', 'epoch']),
          'new-stamp',
        );
      } finally {
        gate.complete();
      }
      await confirmation;
      expect(database.reserves, 0);
      expect(saves, 0);
    },
  );
  test(
    'missing displayed authorization cannot create a new clinical intent',
    () async {
      final database = _RequestDatabase();
      final sdk = sdkExecutor(database);
      observedAuthorization = null;
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsA(isA<CallableFailure>()),
      );
      expect(await journal.find('child', 'family', sdkMessageId), isNull);
      expect(database.reserves, 0);
      expect(saves, 0);
    },
  );
  test(
    'displayed consent is captured before medical authorization awaits',
    () async {
      const messageId = 'request_${_RequestDatabase.requestId}';
      final database = _RequestDatabase()
        ..verifyAuthorization = (authorization) {
          expect(authorization.accountOffGeneration, 0);
          if (authorization.accountOffGeneration !=
              observedAuthorization?.accountOffGeneration) {
            throw StateError('Request consent changed');
          }
        };
      final sdk = ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: executor.clinicalAuthorized,
        save: executor.save,
        observedAuthorization: () => observedAuthorization,
        requestDatabase: database,
      );
      final entered = Completer<void>(), gate = Completer<void>();
      beforeClinical = () {
        if (!entered.isCompleted) entered.complete();
        return gate.future;
      };
      final confirmation = expectLater(
        sdk.confirm(messageId, actualQuantity: 2),
        throwsStateError,
      );
      await entered.future;
      observedAuthorization = (
        epoch: 'epoch',
        accountOffGeneration: 1,
        familyOffGeneration: 0,
      );
      gate.complete();
      await confirmation;
      expect(
        (await journal.find(
          'child',
          'family',
          messageId,
        ))!.authorization!.accountOffGeneration,
        0,
      );
      expect(database.reserves, 1);
      expect(saves, 0);
    },
  );
  for (final partial in [
    'authorization_epoch',
    'account_off_generation',
    'family_off_generation',
  ]) {
    test('partially populated consent is never replaced: $partial', () async {
      final database = _RequestDatabase();
      const messageId = 'request_${_RequestDatabase.requestId}';
      final installation = await chat.fence.nextRegistration();
      await journal.prepare(
        uid: 'child',
        familyId: 'family',
        messageId: messageId,
        installationId: installation['installationId'] as String,
        proof: 'proof',
        actualQuantity: 2,
      );
      final value = partial == 'authorization_epoch' ? 'old' : 7;
      await medical.customStatement(
        'UPDATE family_treatment_journal SET $partial=?',
        [value],
      );
      await expectLater(
        sdkExecutor(database).confirm(messageId, actualQuantity: 2),
        throwsA(isA<CallableFailure>()),
      );
      final row = await medical
          .customSelect('SELECT $partial FROM family_treatment_journal')
          .getSingle();
      expect(row.data[partial], value);
      expect(database.reserves, 0);
      expect(saves, 0);
    });
  }
  for (final revoke in ['account', 'family', 'unchanged']) {
    test(
      'observed consent is durable before SDK reservation and immutable during recovery: $revoke',
      () async {
        const messageId = 'request_${_RequestDatabase.requestId}';
        observedAuthorization = (
          epoch: 'epoch',
          accountOffGeneration: 0,
          familyOffGeneration: 0,
        );
        final database = _RequestDatabase()
          ..reserveOffline = true
          ..verifyAuthorization = (authorization) {
            if (authorization.accountOffGeneration !=
                    observedAuthorization?.accountOffGeneration ||
                authorization.familyOffGeneration !=
                    observedAuthorization?.familyOffGeneration) {
              throw StateError('Request consent changed');
            }
          };
        ConfirmFamilyTreatment sdk() => ConfirmFamilyTreatment(
          chatDb: chat,
          journal: journal,
          currentUid: () => uid,
          clinicalAuthorized: executor.clinicalAuthorized,
          save: executor.save,
          observedAuthorization: () => observedAuthorization,
          requestDatabase: database,
        );
        await expectLater(
          sdk().confirm(messageId, actualQuantity: 2),
          throwsStateError,
        );
        final operation = await journal.find('child', 'family', messageId);
        expect(operation!.authorization, observedAuthorization);
        expect(saves, 0);
        database.reserveOffline = false;
        database.offline = false;
        observedAuthorization = (
          epoch: 'epoch',
          accountOffGeneration: revoke == 'account' ? 1 : 0,
          familyOffGeneration: revoke == 'family' ? 1 : 0,
        );
        if (revoke == 'unchanged') {
          final result = await sdk().confirm(
            messageId,
            actualQuantity: 2,
            recovery: true,
          );
          expect(result.acknowledged, true);
          expect(saves, 1);
        } else {
          await expectLater(
            sdk().confirm(messageId, actualQuantity: 2, recovery: true),
            throwsStateError,
          );
          expect(saves, 0);
        }
        expect(
          (await journal.find('child', 'family', messageId))!.authorization,
          operation.authorization,
        );
      },
    );
  }
  test(
    'offline intent is durable, produces no clinical effect and uses the same proof after retry',
    () async {
      const messageId = 'request_${_RequestDatabase.requestId}';
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: executor.clinicalAuthorized,
        save: executor.save,
        observedAuthorization: () => observedAuthorization,
        requestDatabase: database,
      );
      await expectLater(
        sdk.confirm(messageId, actualQuantity: 2),
        throwsStateError,
      );
      expect(saves, 0);
      final operation = (await journal.find('child', 'family', messageId))!;
      final reservation = database.reservation;
      expect(reservation, isNotNull);
      database.reserveOffline = false;
      database.offline = false;
      await sdk.confirm(messageId, actualQuantity: 2);
      expect(database.reservation, reservation);
      expect(
        (await journal.find('child', 'family', messageId))!.proof,
        operation.proof,
      );
      expect(saves, 1);
    },
  );
  test(
    'lost ACK retries only finalization even after the chat guard is disabled',
    () async {
      const messageId = 'request_${_RequestDatabase.requestId}';
      final database = _RequestDatabase();
      final sdk = ConfirmFamilyTreatment(
        chatDb: chat,
        journal: journal,
        currentUid: () => uid,
        clinicalAuthorized: executor.clinicalAuthorized,
        save: executor.save,
        observedAuthorization: () => observedAuthorization,
        requestDatabase: database,
      );
      final result = await sdk.confirm(messageId, actualQuantity: 2);
      expect(result.mealId, isNotNull);
      expect(result.acknowledged, false);
      await chat.deactivateChat();
      await journal.cancelUnapplied('child');
      final operation = (await journal.find('child', 'family', messageId))!;
      expect(operation.cancelled, false);
      database.offline = false;
      expect(await sdk.finish(operation), true);
      expect(database.reserves, 1);
      expect(database.finishes, 2);
      expect(saves, 1);
      expect(
        (await journal.get(operation.claimId, 'child'))!.acknowledged,
        true,
      );
    },
  );
  test(
    'local OFF cancels only unapplied intents and cannot be undone by ON',
    () async {
      final database = _RequestDatabase()..reserveOffline = true;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      await journal.cancelUnapplied('other');
      expect(
        (await journal.find('child', 'family', sdkMessageId))!.cancelled,
        false,
      );
      await journal.cancelUnapplied('child');
      database.reserveOffline = false;
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsA(isA<CallableFailure>()),
      );
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2, recovery: true),
        throwsA(isA<CallableFailure>()),
      );
      expect(database.reserves, 1);
      expect(saves, 0);
    },
  );
  test(
    'cancellation after reservation but before clinical transaction prevents the effect',
    () async {
      final database = _RequestDatabase()
        ..beforeReserveReturns = () => journal.cancelUnapplied('child');
      await expectLater(
        sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      expect(database.reserves, 1);
      expect(saves, 0);
      expect(await medical.select(medical.meal).get(), isEmpty);
    },
  );
  test(
    'actual quantity requires an explicit matching retry after offline preparation',
    () async {
      final database = _RequestDatabase()
        ..reserveOffline = true
        ..expectedQuantity = 1.5;
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 1.5),
        throwsStateError,
      );
      final operation = await journal.find('child', 'family', sdkMessageId);
      expect(operation!.actualQuantity, 1.5);
      final reservation = database.reservation;
      database.reserveOffline = false;
      database.offline = false;
      await expectLater(
        sdk.confirm(sdkMessageId),
        throwsA(isA<CallableFailure>()),
      );
      expect(saves, 0);
      await sdk.confirm(sdkMessageId, actualQuantity: 1.5);
      expect(database.reservation, reservation);
      expect(saves, 1);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsStateError,
      );
      expect(saves, 1);
      expect(database.reserves, 2);
    },
  );
  for (final amount in [0.0, -1.0, double.nan, double.infinity, 10001.0]) {
    test('invalid consumed quantity cannot prepare or send: $amount', () async {
      final database = _RequestDatabase();
      await expectLater(
        sdkExecutor(database).confirm(sdkMessageId, actualQuantity: amount),
        throwsArgumentError,
      );
      expect(database.reserves, 0);
      expect(await journal.find('child', 'family', sdkMessageId), isNull);
      expect(saves, 0);
    });
  }
  test(
    'a confirmed SDK request without a local result cannot create a replacement meal',
    () async {
      final database = _RequestDatabase()
        ..beforeReserveReturns = () async {
          throw const TreatmentRequestClosed();
        };
      final sdk = sdkExecutor(database);
      await expectLater(
        sdk.confirm(sdkMessageId, actualQuantity: 2),
        throwsA(isA<TreatmentRequestClosed>()),
      );
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      await recoverFamilyTreatmentConsumptions(
        executor: sdk,
        admitted: () => true,
      );
      expect(saves, 0);
      expect(database.reserves, 2);
      expect(database.finishes, 0);
      final operation = await journal.find('child', 'family', sdkMessageId);
      expect(operation!.mealId, isNull);
      expect(operation.cancelled, true);
    },
  );
  test('recovery after OFF retries only committed clinical ACKs', () async {
    final database = _RequestDatabase();
    await sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2);
    final applied = (await journal.find('child', 'family', sdkMessageId))!;
    await journal.prepare(
      uid: 'child',
      familyId: 'family',
      messageId: 'request_unapplied_treatment_test',
      installationId: applied.installationId,
      proof: 'different-proof',
    );
    await chat.deactivateChat();
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect(database.finishes, 2);
    expect(await journal.pendingAcknowledgements('child'), hasLength(1));
    database.offline = false;
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect(await journal.pendingAcknowledgements('child'), isEmpty);
    expect(saves, 1);
    final pending = await journal.find(
      'child',
      'family',
      'request_unapplied_treatment_test',
    );
    expect(pending!.mealId, isNull);
    expect(pending.acknowledged, false);
  });
  test('recovery never sends another account clinical proofs', () async {
    final database = _RequestDatabase();
    await sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2);
    uid = 'other';
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect(database.finishes, 1);
    expect(await journal.pendingAcknowledgements('child'), hasLength(1));
    expect(saves, 1);
  });
  test('UID change during recovery leaves local ACK pending', () async {
    final database = _RequestDatabase();
    await sdkExecutor(database).confirm(sdkMessageId, actualQuantity: 2);
    database.offline = false;
    database.beforeFinishReturns = () async {
      uid = 'other';
    };
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect(await journal.pendingAcknowledgements('child'), hasLength(1));
    expect(saves, 1);
  });
  test(
    'UID change during immediate finalization leaves local ACK pending',
    () async {
      final database = _RequestDatabase()
        ..offline = false
        ..beforeFinishReturns = () async {
          uid = 'other';
        };
      final result = await sdkExecutor(
        database,
      ).confirm(sdkMessageId, actualQuantity: 2);
      expect(result.acknowledged, false);
      expect(await journal.pendingAcknowledgements('child'), hasLength(1));
      expect(saves, 1);
    },
  );
  test('permanent first-page failures cannot starve later ACKs', () async {
    final database = _PaginatedAcknowledgements();
    FamilyTreatmentOperation? last;
    for (var i = 0; i < 21; i++) {
      final operation = await journal.prepare(
        uid: 'child',
        familyId: 'family',
        messageId: 'request_acknowledgement_$i',
        installationId: 'installation',
        proof: 'proof_$i',
        actualQuantity: 2,
      );
      await medical.customStatement(
        'UPDATE family_treatment_journal SET meal_id=42,applied_at=? WHERE claim_id=?',
        [i, operation.claimId],
      );
      last = operation;
    }
    await recoverFamilyTreatmentAcknowledgements(
      journal: journal,
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect(database.attempted, hasLength(20));
    expect((await journal.get(last!.claimId, 'child'))!.acknowledged, false);
    // A new service instance and disabled chat do not reset the durable order.
    await chat.deactivateChat();
    await recoverFamilyTreatmentAcknowledgements(
      journal: FamilyTreatmentJournal(medical),
      requestDatabase: database,
      currentUid: () => uid,
    );
    expect((await journal.get(last.claimId, 'child'))!.acknowledged, true);
    expect(database.attempted[20], 'acknowledgement_20');
    expect(await journal.pendingAcknowledgements('child'), hasLength(20));
    expect(saves, 0);
  });
  for (final invalid in ['off', 'uid', 'guard', 'lease']) {
    test(
      'invalid authorization cannot create a clinical record: $invalid',
      () async {
        final database = _RequestDatabase();
        if (invalid == 'off') {
          database.beforeReserveReturns = () async {
            patient = false;
          };
        }
        if (invalid == 'uid') {
          database.beforeReserveReturns = () async {
            uid = 'other';
          };
        }
        if (invalid == 'guard') {
          database.beforeReserveReturns = () async {
            await chat.deactivateChat();
          };
        }
        if (invalid == 'lease') database.leaseMilliseconds = 0;
        final sdk = ConfirmFamilyTreatment(
          chatDb: chat,
          journal: journal,
          currentUid: () => uid,
          clinicalAuthorized: executor.clinicalAuthorized,
          save: executor.save,
          observedAuthorization: () => observedAuthorization,
          requestDatabase: database,
        );
        await expectLater(
          sdk.confirm(
            'request_${_RequestDatabase.requestId}',
            actualQuantity: 2,
          ),
          throwsStateError,
        );
        expect(database.reserves, 1);
        expect(saves, 0);
        expect(await medical.select(medical.meal).get(), isEmpty);
      },
    );
  }
  test('a caregiver device cannot even prepare a consumption intent', () async {
    patient = false;
    final database = _RequestDatabase();
    final sdk = ConfirmFamilyTreatment(
      chatDb: chat,
      journal: journal,
      currentUid: () => uid,
      clinicalAuthorized: executor.clinicalAuthorized,
      save: executor.save,
      observedAuthorization: () => observedAuthorization,
      requestDatabase: database,
    );
    await expectLater(
      sdk.confirm('request_${_RequestDatabase.requestId}', actualQuantity: 2),
      throwsStateError,
    );
    expect(database.reserves, 0);
    expect(
      await medical
          .customSelect('SELECT * FROM family_treatment_journal')
          .get(),
      isEmpty,
    );
  });
}
