import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/family_sync/active_child_device_guard.dart';
import 'package:diabeatthis/common/family_sync/family_mirror_status.dart';
import 'package:diabeatthis/common/family_sync/family_mirror_integration.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_publisher.dart';
import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/common/family_sync/restore_child_from_cloud_use_case.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_typed_family_mirror_transport.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_child_mirror_restore_downloader.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _InMemoryFirestore implements FirebaseFirestore {
  final Map<String, Map<String, Object?>> docs = {};
  final reads = <String>[];
  int transactions = 0;
  bool failReads = false;
  void Function(String path)? beforeRead;
  final deniedReads = <String>{};

  @override
  Settings get settings => const Settings();

  @override
  DocumentReference<Map<String, Object?>> doc(String documentPath) =>
      _InMemoryDocRef(this, documentPath);

  @override
  CollectionReference<Map<String, Object?>> collection(String collectionPath) =>
      _InMemoryCollectionRef(this, collectionPath);

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    transactions++;
    final tx = _InMemoryTransaction(this);
    final result = await transactionHandler(tx);
    tx.commit();
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ignore: subtype_of_sealed_class
class _InMemoryCollectionRef
    implements CollectionReference<Map<String, Object?>> {
  _InMemoryCollectionRef(this.store, this.path);
  final _InMemoryFirestore store;
  @override
  final String path;

  @override
  DocumentReference<Map<String, Object?>> doc([String? path]) =>
      _InMemoryDocRef(store, '${this.path}/$path');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ignore: subtype_of_sealed_class
class _InMemoryDocRef implements DocumentReference<Map<String, Object?>> {
  _InMemoryDocRef(this.store, this.path);
  final _InMemoryFirestore store;
  @override
  final String path;

  @override
  String get id => path.split('/').last;

  @override
  Future<DocumentSnapshot<Map<String, Object?>>> get([
    GetOptions? options,
  ]) async {
    store.reads.add(path);
    store.beforeRead?.call(path);
    if (store.failReads) throw StateError('Offline');
    if (store.deniedReads.contains(path))
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
    return _InMemorySnapshot(path, store.docs[path]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ignore: subtype_of_sealed_class
class _InMemorySnapshot implements DocumentSnapshot<Map<String, Object?>> {
  _InMemorySnapshot(this.id, Map<String, Object?>? data)
    : _data = data == null ? null : Map<String, Object?>.from(data);

  @override
  final String id;
  final Map<String, Object?>? _data;

  @override
  bool get exists => _data != null;
  @override
  SnapshotMetadata get metadata => _ConfirmedMetadata();

  @override
  Map<String, Object?>? data() =>
      _data == null ? null : Map<String, Object?>.from(_data);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ConfirmedMetadata implements SnapshotMetadata {
  @override
  bool get isFromCache => false;
  @override
  bool get hasPendingWrites => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InMemoryTransaction implements Transaction {
  _InMemoryTransaction(this.store);
  final _InMemoryFirestore store;
  final List<void Function()> _writes = [];

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) async {
    return await documentReference.get();
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    _writes.add(() {
      store.docs[documentReference.path] = Map<String, Object?>.from(
        data as Map<String, Object?>,
      );
    });
    return this;
  }

  @override
  Transaction update(
    DocumentReference<Object?> documentReference,
    Map<Object, Object?> data,
  ) {
    _writes.add(() {
      final current = Map<String, Object?>.from(
        store.docs[documentReference.path] ?? const {},
      );
      for (final entry in data.entries) {
        current[entry.key.toString()] = entry.value;
      }
      store.docs[documentReference.path] = current;
    });
    return this;
  }

  @override
  Transaction delete(DocumentReference<Object?> documentReference) {
    _writes.add(() => store.docs.remove(documentReference.path));
    return this;
  }

  void commit() {
    for (final write in _writes) {
      write();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestRemoteDatabase extends FirestoreRemoteDatabase {
  _TestRemoteDatabase(super.firestore, super.publisherEpoch, this._uid);
  final String _uid;

  @override
  bool get canPublish => true;

  @override
  String? currentUid() => _uid;
}

class _SyntheticRestoreDownloader
    extends FirestoreChildMirrorRestoreDownloader {
  _SyntheticRestoreDownloader(super.firestore);
  bool failFrozen = true;
  final downloadLeases = <String?>[];
  int advisoryCount = 0;
  int countCalls = 0;
  Future<void> Function()? onCount;
  Future<void> Function()? onDownload;
  Map<String, List<DownloadedMirrorRecord>> records = const {};

  @override
  Future<int> countRemoteRecords({
    required String familyId,
    required String sourceId,
    required Future<bool> Function() isCurrentScope,
  }) async {
    countCalls++;
    await onCount?.call();
    return advisoryCount;
  }

  @override
  Future<DownloadedChildMirrorSnapshot?> downloadIfRemoteSourceExists({
    required String childUid,
    required Future<bool> Function() isCurrentScope,
    String? expectedTransferLease,
  }) async {
    if (!await isCurrentScope()) throw StateError('Scope changed');
    downloadLeases.add(expectedTransferLease);
    if (expectedTransferLease != null && failFrozen) {
      throw StateError('Synthetic crash after freeze');
    }
    await onDownload?.call();
    final sourceId = 'a' * 32;
    final store = firestore as _InMemoryFirestore;
    final grant = store.docs['families/family/typedMirrorControls/$sourceId']!;
    return DownloadedChildMirrorSnapshot(
      familyId: 'family',
      ownerUid: childUid,
      sourceId: sourceId,
      consentRevision: grant['consentRevision'] as int,
      grantEnabled: grant['enabled'] as bool,
      recordsByKind: records,
      activeWorkflowLockIds: const [],
      deviceLease: grant['deviceLease'] as String?,
      leaseCounter: grant['leaseCounter'] as int?,
      transferPhase: grant['phase'] as String?,
      executorAssignment: grant['executorAssignment'] as int?,
      sourceSequence:
          store.docs['families/family/mirror/source']?['sequence'] as int?,
    );
  }
}

void main() {
  test('malformed record JSON is isolated before publishing', () async {
    final firestore = _InMemoryFirestore();
    final transport = FirestoreTypedFamilyMirrorTransport(
      firestore,
      currentUid: () => 'child',
      publisherEpoch: 'b' * 32,
    );
    final scope = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: 'a' * 32,
      consentRevision: 1,
      familyId: 'family',
    );
    final columns = familyMirrorIntegrations
        .singleWhere((item) => item.kind == 'meals')
        .columns;
    final payload = <String, Object?>{
      for (final column in columns) column: null,
      'id': 1,
      'status': 'eating-extra',
      'add_on_progress': '{invalid',
    };
    await expectLater(
      transport.publish(
        scope,
        TypedFamilyMirrorChange(
          kind: 'meals',
          id: '1',
          token: 'token',
          payload: payload,
        ),
      ),
      throwsA(isA<TypedMirrorRecordRejected>()),
    );
    expect(firestore.reads, isEmpty);
  });

  test(
    'a frozen transfer with new local rows requires renewed explicit confirmation',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final temp = await Directory.systemTemp.createTemp('restore_reconfirm_');
      addTearDown(() async {
        await db.close();
        await temp.delete(recursive: true);
      });
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
        'sequence': 0,
      };
      firestore.docs[path] = {
        'enabled': false,
        'consentRevision': 2,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      final downloader = _SyntheticRestoreDownloader(firestore);
      final service = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: downloader,
        backupDirectoryProvider: () async => temp,
      );
      Future<bool> current() async => true;
      await expectLater(
        service.transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: current,
        ),
        throwsStateError,
      );
      final lease = firestore.docs[path]!['deviceLease'];
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'Synthetic new local', unitHint: 'g'),
          );
      downloader.failFrozen = false;
      downloader.records = {
        'portions': const [
          DownloadedMirrorRecord(
            kind: 'portions',
            id: '20',
            mirrorId: '20',
            payload: {'id': 20, 'name': 'Synthetic remote', 'unit_hint': 'g'},
          ),
        ],
      };
      await expectLater(
        service.resumePendingTransfer(
          childUid: 'child',
          isCurrentAccount: current,
        ),
        throwsStateError,
      );
      expect(
        (await db.select(db.portion).get()).any(
          (p) => p.name == 'Synthetic new local',
        ),
        true,
      );
      final result = await service.resumePendingTransfer(
        childUid: 'child',
        isCurrentAccount: current,
        allowReplaceLocalData: true,
      );
      expect(result.restored, true);
      expect(firestore.docs[path]!['deviceLease'], lease);
      expect(
        (await db.select(db.portion).get()).single.name,
        'Synthetic remote',
      );
    },
  );

  test('nonempty local database survives an empty frozen copy', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    final temp = await Directory.systemTemp.createTemp('single_download_test_');
    addTearDown(() async {
      await db.close();
      await temp.delete(recursive: true);
    });
    await db
        .into(db.meal)
        .insert(MealCompanion.insert(name: 'Synthetic history'));
    final firestore = _InMemoryFirestore();
    final source = 'a' * 32;
    final path = 'families/family/typedMirrorControls/$source';
    firestore.docs['users/child/family/current'] = {
      'familyId': 'family',
      'role': 'child',
    };
    firestore.docs['families/family/mirror/source'] = {
      'sourceId': source,
      'ownerUid': 'child',
      'sequence': 0,
    };
    firestore.docs[path] = {
      'enabled': false,
      'consentRevision': 2,
      'publisherEpoch': 'test',
      'deviceLease': 'b' * 32,
      'leaseCounter': 1,
    };
    final downloader = _SyntheticRestoreDownloader(firestore)
      ..failFrozen = false;
    final service = RestoreChildFromCloudUseCase(
      db: db,
      remote: _TestRemoteDatabase(firestore, 'test', 'child'),
      downloader: downloader,
      backupDirectoryProvider: () async => temp,
    );
    Future<void> transfer() async {
      await service.transferToThisPhone(
        childUid: 'child',
        isCurrentAccount: () async => true,
        allowReplaceLocalData: true,
      );
    }

    await expectLater(transfer(), throwsStateError);
    expect(downloader.downloadLeases, isEmpty);
    expect(firestore.docs[path]!['deviceLease'], 'b' * 32);
    // An advisory count cannot guarantee the actual copy has non-seed data.
    downloader.advisoryCount = 1;
    await expectLater(transfer(), throwsStateError);
    final lease = firestore.docs[path]!['deviceLease'];
    expect(lease, isNot('b' * 32));
    expect(downloader.downloadLeases, [lease]);
    expect((await db.select(db.meal).get()).single.name, 'Synthetic history');
    expect(await service.hasPendingLocalTransfer('child'), true);
  });

  for (final changeDuringFreeze in [false, true]) {
    test(
      'transfer exports one pre-freeze backup and verifies local state at import (changed=$changeDuringFreeze)',
      () async {
        final db = DatabaseImpl(NativeDatabase.memory());
        final temp = await Directory.systemTemp.createTemp(
          'restore_backup_once_',
        );
        addTearDown(() async {
          await db.close();
          await temp.delete(recursive: true);
        });
        await db
            .into(db.portion)
            .insert(
              PortionCompanion.insert(name: 'Synthetic local', unitHint: 'g'),
            );
        final firestore = _InMemoryFirestore();
        final source = 'a' * 32;
        final path = 'families/family/typedMirrorControls/$source';
        firestore.docs['users/child/family/current'] = {
          'familyId': 'family',
          'role': 'child',
        };
        firestore.docs['families/family/mirror/source'] = {
          'sourceId': source,
          'ownerUid': 'child',
          'sequence': 2,
        };
        firestore.docs[path] = {
          'enabled': true,
          'consentRevision': 1,
          'publisherEpoch': 'test',
          'deviceLease': 'b' * 32,
          'leaseCounter': 1,
        };
        var backupDirectoryCalls = 0;
        final downloader = _SyntheticRestoreDownloader(firestore)
          ..failFrozen = false
          ..advisoryCount = 1
          ..records = {
            'portions': const [
              DownloadedMirrorRecord(
                kind: 'portions',
                id: '20',
                mirrorId: '20',
                payload: {
                  'id': 20,
                  'name': 'Synthetic remote',
                  'unit_hint': 'g',
                },
              ),
            ],
          }
          ..onDownload = () async {
            expect(backupDirectoryCalls, 1);
            expect(firestore.docs[path]!['phase'], 'transferring');
            if (changeDuringFreeze) {
              await db
                  .into(db.portion)
                  .insert(
                    PortionCompanion.insert(
                      name: 'Synthetic newer local',
                      unitHint: 'g',
                    ),
                  );
            }
          };
        final service = RestoreChildFromCloudUseCase(
          db: db,
          remote: _TestRemoteDatabase(firestore, 'test', 'child'),
          downloader: downloader,
          backupDirectoryProvider: () async {
            backupDirectoryCalls++;
            return temp;
          },
        );
        final result = await service.transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: () async => true,
          allowReplaceLocalData: true,
        );
        expect(result.restored, isTrue);
        expect(downloader.countCalls, 1);
        expect(downloader.downloadLeases, [
          firestore.docs[path]!['deviceLease'],
        ]);
        expect(
          backupDirectoryCalls,
          2,
        ); // before freeze and exact-state comparison at import
        final files = await Directory(
          '${temp.path}/restore-backups',
        ).list(recursive: true).where((e) => e is File).toList();
        expect(files.length, changeDuringFreeze ? 2 : 1);
        expect(files.every((f) => f.path.endsWith('/database.json')), isTrue);
        final restored = await db.select(db.portion).get();
        expect(restored.single.name, 'Synthetic remote');
      },
    );
  }

  test(
    'pre-freeze backup failure leaves publisher intact and intent is retryable',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final temp = await Directory.systemTemp.createTemp(
        'restore_backup_failure_',
      );
      addTearDown(() async {
        await db.close();
        await temp.delete(recursive: true);
      });
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'Synthetic local', unitHint: 'g'),
          );
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
        'sequence': 2,
      };
      firestore.docs[path] = {
        'enabled': true,
        'consentRevision': 1,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      bool failBackup = true;
      final downloader = _SyntheticRestoreDownloader(firestore)
        ..failFrozen = false
        ..advisoryCount = 1
        ..records = {
          'portions': const [
            DownloadedMirrorRecord(
              kind: 'portions',
              id: '20',
              mirrorId: '20',
              payload: {'id': 20, 'name': 'Synthetic remote', 'unit_hint': 'g'},
            ),
          ],
        };
      final service = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: downloader,
        backupDirectoryProvider: () async {
          if (failBackup) throw StateError('Synthetic failure');
          return temp;
        },
      );
      await expectLater(
        service.transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: () async => true,
          allowReplaceLocalData: true,
        ),
        throwsStateError,
      );
      expect(firestore.docs[path]!['deviceLease'], 'b' * 32);
      expect(downloader.downloadLeases, isEmpty);
      expect(await service.hasPendingLocalTransfer('child'), isTrue);
      failBackup = false;
      final result = await service.resumePendingTransfer(
        childUid: 'child',
        isCurrentAccount: () async => true,
      );
      expect(result.restored, isTrue);
      expect(downloader.downloadLeases.length, 1);
    },
  );

  test(
    'remote sequence change during final check rolls back local import',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      final temp = await Directory.systemTemp.createTemp('restore_fence_test_');
      addTearDown(() async {
        await db.close();
        await temp.delete(recursive: true);
      });
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'Synthetic local', unitHint: 'g'),
          );
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final sourcePath = 'families/family/mirror/source';
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs[sourcePath] = {
        'sourceId': source,
        'ownerUid': 'child',
        'sequence': 2,
      };
      firestore.docs[path] = {
        'enabled': true,
        'consentRevision': 1,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      final downloader = _SyntheticRestoreDownloader(firestore)
        ..failFrozen = false
        ..advisoryCount = 1
        ..records = {
          'portions': const [
            DownloadedMirrorRecord(
              kind: 'portions',
              id: '20',
              mirrorId: '20',
              payload: {'id': 20, 'name': 'Synthetic remote', 'unit_hint': 'g'},
            ),
          ],
        }
        ..onDownload = () async {
          // The frozen snapshot still sees sequence 2. Simulate the next server
          // check rejecting the source while the local transaction is in flight.
          firestore.beforeRead = (path) {
            if (path == sourcePath) firestore.docs[sourcePath]!['sequence'] = 3;
          };
        };
      final service = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: downloader,
        backupDirectoryProvider: () async => temp,
      );
      await expectLater(
        service.transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: () async => true,
          allowReplaceLocalData: true,
        ),
        throwsStateError,
      );
      expect(
        (await db.select(db.portion).get()).map((row) => row.name),
        contains('Synthetic local'),
      );
      expect(
        (await db.select(db.portion).get()).map((row) => row.name),
        isNot(contains('Synthetic remote')),
      );
      expect(await service.hasPendingLocalTransfer('child'), isTrue);
      expect(firestore.docs[path]!['phase'], 'transferring');
    },
  );

  test(
    'moving source invalidates advisory count and exposes refreshed sequence',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
        'sequence': 1,
      };
      firestore.docs[path] = {
        'enabled': true,
        'consentRevision': 1,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      final downloader = _SyntheticRestoreDownloader(firestore)
        ..advisoryCount = 1
        ..onCount = () async {
          firestore.docs['families/family/mirror/source']!['sequence'] = 2;
        };
      final service = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: downloader,
      );
      final offer = await service.restoreIfRemoteSourceExists(
        childUid: 'child',
        isCurrentAccount: () async => true,
      );
      expect(offer.remoteRecordCount, isNull);
      expect(offer.sourceSequence, 2);
      expect(downloader.countCalls, 1);
    },
  );

  test(
    'durable transfer resumes after freeze without rotating lease again',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'synthetic_transfer_test_',
      );
      final file = File('${tempDir.path}/restore.sqlite');
      var db = DatabaseImpl(NativeDatabase(file));
      addTearDown(() async {
        await db.close();
        await tempDir.delete(recursive: true);
      });
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
      };
      firestore.docs[path] = {
        'enabled': false,
        'consentRevision': 2,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      final remote = _TestRemoteDatabase(firestore, 'test', 'child');
      final downloader = _SyntheticRestoreDownloader(firestore);
      RestoreChildFromCloudUseCase newUseCase() => RestoreChildFromCloudUseCase(
        db: db,
        remote: remote,
        downloader: downloader,
      );
      Future<bool> current() async => true;
      await expectLater(
        newUseCase().transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: current,
        ),
        throwsStateError,
      );
      final frozenLease = firestore.docs[path]!['deviceLease'];
      expect(frozenLease, isNot('b' * 32));
      expect(firestore.docs[path]!['phase'], 'transferring');
      expect(firestore.docs[path]!['leaseCounter'], 2);
      expect(downloader.downloadLeases, [frozenLease]);
      expect(downloader.countCalls, 0);
      // Simulate a process restart: reopen the same SQLite file with a
      // fresh DatabaseImpl and no in-memory transfer state.
      await db.close();
      db = DatabaseImpl(NativeDatabase(file));
      final pending = await newUseCase().restoreIfRemoteSourceExists(
        childUid: 'child',
        isCurrentAccount: current,
      );
      expect(pending.transferPending, isTrue);
      expect(pending.intentPending, isTrue);
      expect(pending.deviceLease, frozenLease);
      downloader.failFrozen = false;
      firestore.reads.clear();
      final result = await newUseCase().transferToThisPhone(
        childUid: 'child',
        isCurrentAccount: current,
      );
      expect(
        firestore.reads.where((p) => p == 'users/child/family/current').length,
        2,
      );
      expect(downloader.countCalls, 0);
      expect(result.restored, isTrue);
      expect(result.grantEnabled, isFalse);
      expect(firestore.docs[path]!['deviceLease'], frozenLease);
      expect(firestore.docs[path]!['phase'], 'active');
      expect(firestore.docs[path]!['leaseCounter'], 3);
      expect(downloader.downloadLeases, [frozenLease, frozenLease]);
      expect(
        await db
            .customSelect('SELECT * FROM child_cloud_transfer_intent')
            .get(),
        isEmpty,
      );
    },
  );

  test(
    'fresh phone can explicitly resume an abandoned remote transfer',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
      };
      firestore.docs[path] = {
        'enabled': false,
        'consentRevision': 2,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 3,
        'executorAssignment': 2,
        'phase': 'transferring',
      };
      final downloader = _SyntheticRestoreDownloader(firestore)
        ..failFrozen = false;
      final service = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: downloader,
      );
      final offer = await service.restoreIfRemoteSourceExists(
        childUid: 'child',
        isCurrentAccount: () async => true,
      );
      expect(offer.remoteTransferInProgress, true);
      expect(offer.transferPending, false);
      final result = await service.transferToThisPhone(
        childUid: 'child',
        isCurrentAccount: () async => true,
      );
      expect(result.restored, true);
      expect(firestore.docs[path]!['phase'], 'active');
      expect(firestore.docs[path]!['deviceLease'], isNot('b' * 32));
      expect(firestore.docs[path]!['retiredDeviceLeases'], contains('b' * 32));
      expect(downloader.downloadLeases, [firestore.docs[path]!['deviceLease']]);
    },
  );

  test('confirmed remote reset retires only stale transfer intent', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final firestore = _InMemoryFirestore();
    final source = 'a' * 32;
    final path = 'families/family/typedMirrorControls/$source';
    firestore.docs['users/child/family/current'] = {
      'familyId': 'family',
      'role': 'child',
    };
    firestore.docs['families/family/mirror/source'] = {
      'sourceId': source,
      'ownerUid': 'child',
    };
    firestore.docs[path] = {
      'enabled': true,
      'consentRevision': 1,
      'publisherEpoch': 'test',
      'deviceLease': 'b' * 32,
      'leaseCounter': 1,
    };
    final useCase = RestoreChildFromCloudUseCase(
      db: db,
      remote: _TestRemoteDatabase(firestore, 'test', 'child'),
      downloader: _SyntheticRestoreDownloader(firestore),
    );
    Future<bool> current() async => true;
    await expectLater(
      useCase.transferToThisPhone(childUid: 'child', isCurrentAccount: current),
      throwsStateError,
    );
    expect(await useCase.hasPendingLocalTransfer('child'), isTrue);
    firestore.failReads = true;
    await expectLater(
      useCase.restoreIfRemoteSourceExists(
        childUid: 'child',
        isCurrentAccount: current,
      ),
      throwsStateError,
    );
    expect(await useCase.hasPendingLocalTransfer('child'), isTrue);
    firestore.failReads = false;
    final replacement = 'c' * 32;
    firestore.docs['families/family/mirror/source']!['sourceId'] = replacement;
    firestore.docs['families/family/typedMirrorControls/$replacement'] = {
      'enabled': true,
      'consentRevision': 1,
      'publisherEpoch': 'test',
      'deviceLease': 'd' * 32,
      'leaseCounter': 1,
    };
    final probe = await useCase.restoreIfRemoteSourceExists(
      childUid: 'child',
      isCurrentAccount: current,
    );
    expect(probe.transferPending, isFalse);
    expect(probe.sourceId, replacement);
    expect(await useCase.hasPendingLocalTransfer('child'), isFalse);
  });
  test(
    'empty remote snapshot cannot freeze publisher when local rows exist',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db
          .into(db.portion)
          .insert(
            PortionCompanion.insert(name: 'synthetic custom', unitHint: 'g'),
          );
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final path = 'families/family/typedMirrorControls/$source';
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
      };
      firestore.docs[path] = {
        'enabled': true,
        'consentRevision': 2,
        'publisherEpoch': 'test',
        'deviceLease': 'b' * 32,
        'leaseCounter': 1,
      };
      final useCase = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
        downloader: _SyntheticRestoreDownloader(firestore),
      );
      await expectLater(
        useCase.transferToThisPhone(
          childUid: 'child',
          isCurrentAccount: () async => true,
          allowReplaceLocalData: true,
        ),
        throwsStateError,
      );
      expect(firestore.docs[path]!['deviceLease'], 'b' * 32);
      expect(await useCase.countLocalUserRecords(), greaterThan(0));
    },
  );

  test(
    'history capability distinguishes older rules from unavailable connection',
    () async {
      final firestore = _InMemoryFirestore();
      final downloader = FirestoreChildMirrorRestoreDownloader(firestore);
      const path = 'families/family/mirror/stressConsent';
      expect(
        await downloader.supportsHistoryProjection('family'),
        isTrue,
      ); // missing consent on current rules
      firestore.deniedReads.add(path);
      expect(await downloader.supportsHistoryProjection('family'), isFalse);
      firestore.failReads = true;
      await expectLater(
        downloader.supportsHistoryProjection('family'),
        throwsStateError,
      );
    },
  );

  test('admission watch recovers from error and normal completion', () async {
    final streams = <StreamController<int>>[];
    final failures = <int>[];
    final values = <int>[];
    final subscription = retryFamilyAdmissionWatch(
      () {
        final controller = StreamController<int>();
        streams.add(controller);
        return controller.stream;
      },
      onUnavailable: () => failures.add(streams.length),
      retryDelay: (_) => Duration.zero,
    ).listen(values.add);
    await Future<void>.delayed(Duration.zero);
    streams.first.add(1);
    streams.first.addError(StateError('offline'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(streams.length, 2);
    streams[1].add(2);
    await streams[1].close();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    streams[2].add(3);
    await Future<void>.delayed(Duration.zero);
    expect(values, [1, 2, 3]);
    expect(failures, [1, 2]);
    await subscription.cancel();
    await streams[2].close();
    await Future<void>.delayed(Duration.zero);
    expect(streams.length, 3);
    await streams.first.close();
  });

  test('admission retry delays start at 30, 60, then 120 seconds', () async {
    final delays = <Duration>[];
    final complete = Completer<void>();
    final recovered = StreamController<int>();
    final subscription = retryFamilyAdmissionWatch<int>(
      () => delays.length < 3
          ? Stream.error(StateError('offline'))
          : (recovered..add(7)).stream,
      onUnavailable: () {},
      retryDelay: (failures) {
        delays.add(familyPushRetryDelay(failures));
        return Duration.zero;
      },
    ).listen((_) => complete.complete());
    await complete.future;
    await subscription.cancel();
    await recovered.close();
    expect(delays, [
      const Duration(seconds: 30),
      const Duration(seconds: 60),
      const Duration(seconds: 120),
    ]);
  });

  test('legacy grant recognizes configured phone with a local lease', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final source = 'a' * 32;
    final lease = 'b' * 32;
    await db.customStatement(
      "UPDATE family_sync_identity SET owner_uid='child', source_id=?, device_lease=? WHERE singleton=1",
      [source, lease],
    );
    final firestore = _InMemoryFirestore();
    firestore.docs['users/child/family/current'] = {
      'familyId': 'family',
      'role': 'child',
    };
    firestore.docs['families/family/mirror/source'] = {
      'sourceId': source,
      'ownerUid': 'child',
    };
    final grant = {'enabled': true};
    firestore.docs['families/family/typedMirrorControls/$source'] = grant;
    final useCase = RestoreChildFromCloudUseCase(
      db: db,
      remote: _TestRemoteDatabase(firestore, 'test', 'child'),
    );
    Future<RestoreChildFromCloudResult> probe() =>
        useCase.restoreIfRemoteSourceExists(
          childUid: 'child',
          isCurrentAccount: () async => true,
        );
    expect((await probe()).alreadyInstalled, isTrue);
    firestore.docs['families/family/typedMirrorControls/$source'] = {
      'enabled': true,
      'deviceLease': 'c' * 32,
    };
    expect((await probe()).alreadyInstalled, isFalse);
    firestore.docs['families/family/typedMirrorControls/$source'] = {
      'enabled': true,
      'deviceLease': lease,
      'phase': 'active',
    };
    expect((await probe()).alreadyInstalled, isTrue);
  });

  test(
    'stale pending restore remains blocked offline and retires after confirmed takeover',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final firestore = _InMemoryFirestore();
      final source = 'a' * 32;
      final lease = 'b' * 32;
      await db.customStatement(
        "UPDATE family_sync_identity SET owner_uid=?, source_id=?, device_lease=?, enabled=1, conflict_state='foreign_source', conflict_remote_source_id=? WHERE singleton=1",
        ['child', source, lease, 'restore:$source'],
      );
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'sourceId': source,
        'ownerUid': 'child',
      };
      firestore.docs['families/family/typedMirrorControls/$source'] = {
        'deviceLease': lease,
        'phase': 'transferring',
      };
      final useCase = RestoreChildFromCloudUseCase(
        db: db,
        remote: _TestRemoteDatabase(firestore, 'test', 'child'),
      );
      Future<RestoreChildFromCloudResult> probe() =>
          useCase.restoreIfRemoteSourceExists(
            childUid: 'child',
            isCurrentAccount: () async => true,
          );
      final store = TypedFamilyMirrorStore(db);
      expect((await probe()).transferPending, isTrue);
      firestore.failReads = true;
      await expectLater(probe(), throwsA(anything));
      expect(
        (await store.readConflictState('child')).remoteSourceId,
        'restore:$source',
      );
      firestore.failReads = false;
      firestore
              .docs['families/family/typedMirrorControls/$source']!['deviceLease'] =
          'c' * 32;
      expect((await probe()).transferPending, isFalse);
      expect((await store.readConflictState('child')).state, 'superseded');
      expect((await store.readConflictState('child')).remoteSourceId, source);
      Future<void> armMarker() => db.customStatement(
        "UPDATE family_sync_identity SET conflict_state='foreign_source', conflict_remote_source_id=? WHERE singleton=1",
        ['restore:$source'],
      );
      await armMarker();
      final replacement = 'd' * 32;
      firestore.docs['families/family/mirror/source']!['sourceId'] =
          replacement;
      firestore.docs['families/family/typedMirrorControls/$replacement'] = {
        'deviceLease': 'e' * 32,
        'phase': 'active',
      };
      expect((await probe()).transferPending, isFalse);
      expect(
        (await store.readConflictState('child')).remoteSourceId,
        replacement,
      );
      await armMarker();
      firestore.docs.remove('users/child/family/current');
      expect((await probe()).sourceId, isNull);
      expect((await store.readConflictState('child')).state, 'foreign_source');
      expect((await store.readConflictState('child')).remoteSourceId, isNull);
    },
  );

  test(
    'push registration revalidates only after relevant scope change',
    () async {
      final gate = FamilyPushRegistrationGate();
      const intent = 'same-chat-scope';
      expect(
        gate.shouldCheck(intent, force: false, desired: true, localReady: true),
        isTrue,
      );
      gate.complete(intent);
      for (var i = 0; i < 100; i++) {
        expect(
          gate.shouldCheck(
            intent,
            force: false,
            desired: true,
            localReady: true,
          ),
          isFalse,
        );
      }
      expect(
        gate.shouldCheck(intent, force: true, desired: true, localReady: true),
        isTrue,
      );
      expect(
        await resolveFamilyPushAdmission(
          () async => FamilyDeviceAdmissionState.admitted,
        ),
        isTrue,
      );
      expect(
        await resolveFamilyPushAdmission(
          () async => FamilyDeviceAdmissionState.denied,
        ),
        isFalse,
      );
      await expectLater(
        resolveFamilyPushAdmission(
          () async => FamilyDeviceAdmissionState.unavailable,
        ),
        throwsStateError,
      );
      expect(familyPushRetryDelay(1), const Duration(seconds: 30));
      expect(familyPushRetryDelay(2), const Duration(minutes: 1));
      expect(familyPushRetryDelay(20), const Duration(minutes: 30));
    },
  );

  test(
    'remote family admission follows active device and transfer state',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      const source = '0123456789abcdef0123456789abcdef';
      const lease = '11111111111111111111111111111111';
      await db.customStatement(
        'UPDATE family_sync_identity SET owner_uid=?, source_id=?, device_lease=? WHERE singleton=1',
        ['child', source, lease],
      );
      final firestore = _InMemoryFirestore();
      firestore.docs['users/child/family/current'] = {
        'familyId': 'family',
        'role': 'child',
      };
      firestore.docs['families/family/mirror/source'] = {
        'ownerUid': 'child',
        'sourceId': source,
      };
      final grant = <String, Object?>{
        'sourceId': source,
        'phase': 'active',
        'deviceLease': lease,
      };
      firestore.docs['families/family/typedMirrorControls/$source'] = grant;
      final guard = ActiveChildDeviceGuard(
        firestore,
        TypedFamilyMirrorStore(db),
        () => 'child',
      );
      expect(await guard.check('child'), FamilyDeviceAdmissionState.admitted);
      firestore.failReads = true;
      expect(
        await guard.check('child'),
        FamilyDeviceAdmissionState.unavailable,
      );
      firestore.failReads = false;
      grant['phase'] = 'transferring';
      expect(await guard.check('child'), FamilyDeviceAdmissionState.denied);
      grant['phase'] = 'active';
      grant['deviceLease'] = '22222222222222222222222222222222';
      expect(await guard.allows('child'), false);
      grant.remove('deviceLease');
      expect(
        await guard.check('child'),
        FamilyDeviceAdmissionState.unavailable,
      );
      await db.customStatement(
        "UPDATE family_sync_identity SET device_lease=NULL WHERE singleton=1",
      );
      expect(await guard.check('child'), FamilyDeviceAdmissionState.admitted);
      await db.customStatement(
        "UPDATE family_sync_identity SET device_lease=? WHERE singleton=1",
        [lease],
      );
      grant['deviceLease'] = lease;
      firestore.deniedReads.add('families/family/typedMirrorControls/$source');
      expect(await guard.check('child'), FamilyDeviceAdmissionState.denied);
      firestore.deniedReads.clear();
      await db.customStatement('''
        CREATE TABLE IF NOT EXISTS child_cloud_transfer_intent (
          owner_uid TEXT PRIMARY KEY NOT NULL, family_id TEXT NOT NULL,
          source_id TEXT NOT NULL, new_lease TEXT NOT NULL,
          previous_lease TEXT, previous_counter INTEGER, previous_phase TEXT,
          consent_revision INTEGER NOT NULL, grant_enabled INTEGER NOT NULL,
          replace_local INTEGER NOT NULL, backup_path TEXT
        )
      ''');
      await db.customStatement(
        "INSERT INTO child_cloud_transfer_intent "
        "(owner_uid, family_id, source_id, new_lease, consent_revision, "
        "grant_enabled, replace_local) VALUES (?, ?, ?, ?, 1, 1, 0)",
        ['child', 'family', source, lease],
      );
      firestore.reads.clear();
      expect(await guard.check('child'), FamilyDeviceAdmissionState.denied);
      expect(firestore.reads, ['users/child/family/current']);
      // Caregivers retain independent device access even when local child
      // transfer metadata is present.
      firestore.docs['users/child/family/current']!['role'] =
          'managingCaregiver';
      expect(await guard.allows('child'), true);
    },
  );
  test(
    'reconcile adopts a legacy grant and persists its executor floor',
    () async {
      final firestore = _InMemoryFirestore();
      firestore.docs['users/child-1/family/current'] = {'familyId': 'fam-1'};
      firestore.docs['families/fam-1/mirror/source'] = {
        'ownerUid': 'child-1',
        'sourceId': 'source-1',
      };
      const grantPath = 'families/fam-1/typedMirrorControls/source-1';
      firestore.docs[grantPath] = {
        'sourceId': 'source-1',
        'consentRevision': 3,
        'publisherEpoch': '1',
        'enabled': true,
        'executorAssignment': 8,
      };
      final remote = _TestRemoteDatabase(firestore, '1', 'child-1');
      const scope = TypedFamilyMirrorScope(
        ownerUid: 'child-1',
        sourceId: 'source-1',
        consentRevision: 3,
        deviceLease: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      final outcome = await remote.reconcileGrantOutcome(
        scope: scope,
        enabled: true,
        permitted: () async => true,
      );
      expect(outcome.status, ReconcileGrantStatus.reconciled);
      expect(outcome.executorAssignment, 9);
      expect(firestore.docs[grantPath]?['deviceLease'], scope.deviceLease);
      expect(firestore.docs[grantPath]?['consentRevision'], 3);
      final repeated = await remote.reconcileGrantOutcome(
        scope: scope,
        enabled: true,
        permitted: () async => true,
      );
      expect(repeated.executorAssignment, 9);
    },
  );

  for (final adoptedRevision in [3, 7]) {
    test(
      'disabled legacy grant can adopt at revision $adoptedRevision without enabling',
      () async {
        final firestore = _InMemoryFirestore();
        const familyId = 'family';
        final source = 'a' * 32;
        final lease = 'b' * 32;
        final path = 'families/$familyId/typedMirrorControls/$source';
        firestore.docs['users/child/family/current'] = {
          'familyId': familyId,
          'role': 'child',
        };
        firestore.docs['families/$familyId/mirror/source'] = {
          'ownerUid': 'child',
          'sourceId': source,
        };
        firestore.docs[path] = {
          'sourceId': source,
          'consentRevision': 3,
          'publisherEpoch': 'test',
          'enabled': false,
          'executorAssignment': 8,
        };
        final remote = _TestRemoteDatabase(firestore, 'test', 'child');
        Future<ReconcileGrantOutcome> reconcile(
          int revision, {
          required bool enabled,
        }) => remote.reconcileGrantOutcome(
          scope: TypedFamilyMirrorScope(
            ownerUid: 'child',
            sourceId: source,
            consentRevision: revision,
            deviceLease: lease,
          ),
          enabled: enabled,
          permitted: () async => true,
        );
        final conflicting = await reconcile(3, enabled: true);
        expect(conflicting.status, ReconcileGrantStatus.unavailable);
        expect(firestore.docs[path]?['deviceLease'], isNull);
        expect(firestore.docs[path]?['enabled'], isFalse);
        final adopted = await reconcile(adoptedRevision, enabled: false);
        expect(adopted.status, ReconcileGrantStatus.reconciled);
        expect(adopted.executorAssignment, 9);
        expect(firestore.docs[path]?['enabled'], isFalse);
        expect(firestore.docs[path]?['consentRevision'], adoptedRevision);
        expect(firestore.docs[path]?['leaseCounter'], 1);
        expect(firestore.docs[path]?['deviceLease'], lease);
        final disabledBump = await reconcile(
          adoptedRevision + 2,
          enabled: false,
        );
        expect(disabledBump.status, ReconcileGrantStatus.reconciled);
        expect(firestore.docs[path]?['enabled'], isFalse);
        expect(firestore.docs[path]?['consentRevision'], adoptedRevision + 2);
        expect(firestore.docs[path]?['leaseCounter'], 2);
        expect(
          (await reconcile(adoptedRevision + 2, enabled: true)).status,
          ReconcileGrantStatus.unavailable,
        );
        expect(
          (await reconcile(adoptedRevision + 1, enabled: true)).status,
          ReconcileGrantStatus.unavailable,
        );
        expect(firestore.docs[path]?['enabled'], isFalse);
        final enable = await reconcile(adoptedRevision + 4, enabled: true);
        expect(enable.status, ReconcileGrantStatus.reconciled);
        expect(firestore.docs[path]?['enabled'], isTrue);
        expect(firestore.docs[path]?['consentRevision'], adoptedRevision + 4);
        expect(firestore.docs[path]?['leaseCounter'], 3);
        expect(firestore.docs[path]?['deviceLease'], lease);
        expect(
          (await reconcile(adoptedRevision + 4, enabled: false)).status,
          ReconcileGrantStatus.unavailable,
        );
        expect(firestore.docs[path]?['enabled'], isTrue);
      },
    );
  }

  test('reconcileGrantOutcome detects foreignSource', () async {
    final firestore = _InMemoryFirestore();
    firestore.docs['users/child-1/family/current'] = {'familyId': 'fam-1'};
    firestore.docs['families/fam-1/mirror/source'] = {
      'ownerUid': 'child-1',
      'sourceId': 'remote-source-99',
    };
    final remote = _TestRemoteDatabase(firestore, '1', 'child-1');
    const scope = TypedFamilyMirrorScope(
      ownerUid: 'child-1',
      sourceId: 'local-source-1',
      consentRevision: 1,
      deviceLease: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    final outcome = await remote.reconcileGrantOutcome(
      scope: scope,
      enabled: true,
      permitted: () async => true,
    );
    expect(outcome.status, ReconcileGrantStatus.foreignSource);
    expect(outcome.familyId, 'fam-1');
    expect(outcome.remoteSourceId, 'remote-source-99');
  });

  test(
    'takeoverSource preserves consentRevision when enabled or disabled',
    () async {
      final firestore = _InMemoryFirestore();
      firestore.docs['users/child-1/family/current'] = {'familyId': 'fam-1'};
      firestore.docs['families/fam-1/mirror/source'] = {
        'ownerUid': 'child-1',
        'sourceId': 'source-1',
      };
      firestore.docs['families/fam-1/typedMirrorControls/source-1'] = {
        'sourceId': 'source-1',
        'consentRevision': 3,
        'publisherEpoch': '1',
        'enabled': true,
      };
      final remote = _TestRemoteDatabase(firestore, '1', 'child-1');

      final first = await remote.takeoverSource(
        ownerUid: 'child-1',
        sourceId: 'source-1',
        newDeviceLease: '11111111111111111111111111111111',
        permitted: () async => true,
      );
      expect(first.familyId, 'fam-1');
      expect(first.consentRevision, 3);
      expect(first.executorAssignment, 1);

      firestore
              .docs['families/fam-1/typedMirrorControls/source-1']!['enabled'] =
          false;
      final second = await remote.takeoverSource(
        ownerUid: 'child-1',
        sourceId: 'source-1',
        newDeviceLease: '22222222222222222222222222222222',
        permitted: () async => true,
      );
      expect(second.consentRevision, 3);
      expect(
        firestore
            .docs['families/fam-1/typedMirrorControls/source-1']?['enabled'],
        false,
      );
      expect(second.executorAssignment, 2);
      expect(
        firestore
            .docs['families/fam-1/typedMirrorControls/source-1']!['leaseCounter'],
        2,
      );
      expect(
        firestore
            .docs['families/fam-1/typedMirrorControls/source-1']!['retiredDeviceLeases'],
        ['11111111111111111111111111111111'],
      );
    },
  );

  test('reset verification never rotates an unconfirmed generation', () async {
    final firestore = _InMemoryFirestore();
    final oldSource = 'a' * 32;
    final replacement = 'b' * 32;
    final lease = 'c' * 32;
    const sourcePath = 'families/family/mirror/source';
    firestore.docs['users/child/family/current'] = {
      'familyId': 'family',
      'role': 'child',
    };
    firestore.docs[sourcePath] = {
      'ownerUid': 'child',
      'sourceId': oldSource,
      'sequence': 5,
    };
    firestore.docs['families/family/typedMirrorControls/$oldSource'] = {
      'sourceId': oldSource,
      'consentRevision': 3,
      'publisherEpoch': 'test',
      'enabled': false,
    };
    final remote = _TestRemoteDatabase(firestore, 'test', 'child');
    Future<({String familyId, int consentRevision, bool enabled})> reset({
      required bool allowRotation,
    }) => remote.resetSource(
      ownerUid: 'child',
      expectedSourceId: oldSource,
      replacementSourceId: replacement,
      deviceLease: lease,
      permitted: () async => true,
      allowRotation: allowRotation,
    );
    await expectLater(
      reset(allowRotation: false),
      throwsA(isA<CloudResetNeedsConfirmation>()),
    );
    expect(firestore.docs[sourcePath]?['sourceId'], oldSource);
    expect(
      firestore.docs['families/family/typedMirrorControls/$replacement'],
      isNull,
    );
    final committed = await reset(allowRotation: true);
    final verified = await reset(allowRotation: false);
    expect(verified, committed);
    expect(verified.enabled, isFalse);
    expect(firestore.docs[sourcePath]?['sourceId'], replacement);
    expect(firestore.docs[sourcePath]?['sequence'], 0);
    firestore.docs.remove('users/child/family/current');
    await expectLater(
      reset(allowRotation: false),
      throwsA(isA<CloudResetNeedsConfirmation>()),
    );
    expect(firestore.docs[sourcePath]?['sourceId'], replacement);
  });

  test('restore freeze and finish preserve the disabled grant', () async {
    final firestore = _InMemoryFirestore();
    firestore.docs['users/child-1/family/current'] = {
      'familyId': 'fam-1',
      'role': 'child',
    };
    firestore.docs['families/fam-1/mirror/source'] = {
      'ownerUid': 'child-1',
      'sourceId': 'source-1',
    };
    const path = 'families/fam-1/typedMirrorControls/source-1';
    firestore.docs[path] = {
      'sourceId': 'source-1',
      'consentRevision': 3,
      'publisherEpoch': '1',
      'enabled': false,
    };
    final remote = _TestRemoteDatabase(firestore, '1', 'child-1');
    const lease = '11111111111111111111111111111111';
    final result = await remote.takeoverSource(
      ownerUid: 'child-1',
      sourceId: 'source-1',
      newDeviceLease: lease,
      permitted: () async => true,
      expectedConsentRevision: 3,
      expectedGrantEnabled: false,
    );
    expect(result.consentRevision, 3);
    expect(firestore.docs[path]!['enabled'], false);
    expect(firestore.docs[path]!['phase'], 'transferring');
    await remote.finishCloudRestore(
      ownerUid: 'child-1',
      familyId: 'fam-1',
      sourceId: 'source-1',
      deviceLease: lease,
      permitted: () async => true,
    );
    expect(firestore.docs[path]!['phase'], 'active');
    expect(firestore.docs[path]!['enabled'], false);
    expect(firestore.docs[path]!['consentRevision'], 3);
  });

  test(
    'publish includes deviceLease and throws TypedMirrorSourceSupersededException on mismatch',
    () async {
      final firestore = _InMemoryFirestore();
      firestore.docs['users/child-1/family/current'] = {'familyId': 'fam-1'};
      firestore.docs['families/fam-1/mirror/source'] = {
        'ownerUid': 'child-1',
        'sourceId': '0123456789abcdef0123456789abcdef',
      };
      firestore
          .docs['families/fam-1/typedMirrorControls/0123456789abcdef0123456789abcdef'] = {
        'sourceId': '0123456789abcdef0123456789abcdef',
        'consentRevision': 1,
        'publisherEpoch': '0123456789abcdef0123456789abcdef',
        'enabled': true,
        'deviceLease': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        'leaseCounter': 1,
      };
      final transport = FirestoreTypedFamilyMirrorTransport(
        firestore,
        currentUid: () => 'child-1',
        publisherEpoch: '0123456789abcdef0123456789abcdef',
      );
      firestore.docs['families/fam-1/entries/data/meals/1'] = {'id': '1'};
      const change = TypedFamilyMirrorChange(
        kind: 'meals',
        id: '1',
        token: 'tok-1',
        payload: null,
      );

      await transport.publish(
        const TypedFamilyMirrorScope(
          ownerUid: 'child-1',
          sourceId: '0123456789abcdef0123456789abcdef',
          consentRevision: 1,
          familyId: 'fam-1',
          deviceLease: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        ),
        change,
      );
      expect(
        firestore
            .docs['families/fam-1/typedMirrorDeleteProofs/0123456789abcdef0123456789abcdef']?['deviceLease'],
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );

      await expectLater(
        () => transport.publish(
          const TypedFamilyMirrorScope(
            ownerUid: 'child-1',
            sourceId: '0123456789abcdef0123456789abcdef',
            consentRevision: 1,
            familyId: 'fam-1',
            deviceLease: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          ),
          change,
        ),
        throwsA(isA<TypedMirrorSourceSupersededException>()),
      );
    },
  );

  test(
    '25 ordinary upserts share one transaction and two confirmed reads',
    () async {
      final firestore = _InMemoryFirestore();
      const family = 'family';
      final source = 'a' * 32, lease = 'b' * 32, epoch = 'c' * 32;
      final membership = 'users/child/family/current';
      final grant = 'families/$family/typedMirrorControls/$source';
      firestore.docs[membership] = {'familyId': family, 'role': 'child'};
      firestore.docs[grant] = {
        'sourceId': source,
        'consentRevision': 1,
        'publisherEpoch': epoch,
        'enabled': true,
        'deviceLease': lease,
        'leaseCounter': 1,
      };
      final transport = FirestoreTypedFamilyMirrorTransport(
        firestore,
        currentUid: () => 'child',
        publisherEpoch: epoch,
      );
      final changes = [
        for (var i = 1; i <= 25; i++)
          TypedFamilyMirrorChange(
            kind: 'portions',
            id: '$i',
            token: 'synthetic-$i',
            payload: {
              'id': i,
              'name': 'Synthetic portion $i',
              'unit_hint': 'g',
            },
          ),
      ];
      await transport.publishBatch(
        TypedFamilyMirrorScope(
          ownerUid: 'child',
          sourceId: source,
          consentRevision: 1,
          familyId: family,
          deviceLease: lease,
        ),
        changes,
        permitted: () async => true,
      );
      expect(firestore.transactions, 1);
      expect(firestore.reads, [membership, grant]);
      for (final change in changes) {
        final stored = firestore
            .docs['families/$family/entries/data/portions/${change.id}'];
        expect(stored?['payload'], change.payload);
        expect(stored?['sourceId'], source);
        expect(stored?['deviceLease'], lease);
        expect(stored?['deleted'], isFalse);
      }
    },
  );

  test('reset generation tombstone does not read retired payload', () async {
    final firestore = _InMemoryFirestore();
    final source = 'a' * 32;
    final previous = 'b' * 32;
    final lease = 'c' * 32;
    final epoch = 'd' * 32;
    const family = 'family';
    const destination = 'families/family/entries/data/portions/1';
    firestore.docs['users/child/family/current'] = {'familyId': family};
    firestore.docs['families/family/typedMirrorControls/$source'] = {
      'sourceId': source,
      'previousSourceId': previous,
      'publisherEpoch': epoch,
      'consentRevision': 1,
      'enabled': true,
      'deviceLease': lease,
      'leaseCounter': 1,
    };
    firestore.docs[destination] = {'sourceId': previous};
    final transport = FirestoreTypedFamilyMirrorTransport(
      firestore,
      currentUid: () => 'child',
      publisherEpoch: epoch,
    );
    await transport.publish(
      TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: source,
        familyId: family,
        consentRevision: 1,
        deviceLease: lease,
      ),
      const TypedFamilyMirrorChange(
        kind: 'portions',
        id: '1',
        token: 'test',
        payload: null,
      ),
    );
    expect(firestore.reads, isNot(contains(destination)));
    expect(firestore.docs[destination], isNull);
  });

  test(
    'local transfer marker survives unrelated conflict clear and write',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final store = TypedFamilyMirrorStore(db);
      await db.customStatement(
        "UPDATE family_sync_identity SET owner_uid='child', enabled=1, conflict_state='foreign_source', conflict_remote_source_id='restore:source'",
      );
      await store.clearConflictState('child');
      await store.recordConflictState(ownerUid: 'child', state: 'superseded');
      final conflict = await store.readConflictState('child');
      expect(conflict.remoteSourceId, 'restore:source');
      expect(conflict.state, 'foreign_source');
    },
  );

  test('retired disabled source has no closure or recurring conflict', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final store = TypedFamilyMirrorStore(db);
    await db.customStatement(
      "UPDATE family_sync_identity SET owner_uid='child', enabled=1, enabled_revision=1",
    );
    await db.customStatement(
      "INSERT OR REPLACE INTO family_mirror_transport_mode(singleton, typed) VALUES(1,1)",
    );
    await store.recordConflictState(ownerUid: 'child', state: 'superseded');
    var updates = 0;
    final subscription = db.tableUpdates().listen((event) {
      if (event.any((update) => update.table == 'family_sync_identity'))
        updates++;
    });
    addTearDown(subscription.cancel);
    await store.disableSharing('child');
    await store.clearConflictState('child');
    await Future<void>.delayed(Duration.zero);
    expect(updates, 1);
    expect(await store.hasPendingClosure('child'), isFalse);
    await store.recordConflictState(ownerUid: 'child', state: 'superseded');
    expect((await store.readConflictState('child')).state, isNull);
  });

  test(
    'store conflict state transitions FamilyMirrorStatus to superseded and clears',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement(
        "UPDATE family_sync_identity SET owner_uid='child-1', source_id='src-1', enabled=1, enabled_revision=1 WHERE singleton=1",
      );
      final store = TypedFamilyMirrorStore(db);
      await db.customStatement(
        'UPDATE family_mirror_transport_mode SET typed = 1 WHERE singleton = 1',
      );

      await store.recordConflictState(ownerUid: 'child-1', state: 'superseded');
      expect(await readFamilyMirrorStatus(db), FamilyMirrorStatus.superseded);

      await store.clearConflictState('child-1');
      expect(await readFamilyMirrorStatus(db), FamilyMirrorStatus.waiting);
    },
  );
}
