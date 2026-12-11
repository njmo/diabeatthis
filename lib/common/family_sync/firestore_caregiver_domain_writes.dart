import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import 'typed_caregiver_operation_receiver.dart';

final class CaregiverDraftRejected implements Exception {
  const CaregiverDraftRejected();
}

/// Transport for documents whose domain ID is assigned by the child's Drift.
class FirestoreCaregiverDomainWrites {
  const FirestoreCaregiverDomainWrites(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  static const pendingPageSize = 50;

  static const typedDraftKinds = [
    'ingredients',
    'meals',
    'activities',
    'activitySchedules',
    'activityOccurrences',
    'activityLogs',
  ];

  String newOperationId() =>
      'draft_${firestore.collection('families').doc().id}';

  Future<CollectionReference<Map<String, dynamic>>> _documents(
    String memberUid, {
    String kind = 'ingredients',
    String? expectedFamilyId,
  }) async {
    final familyId = await readFamilyEntryScope(firestore, memberUid);
    if (expectedFamilyId != null && familyId != expectedFamilyId) {
      throw StateError('Caregiver operation family changed');
    }
    return familyEntries(firestore, familyId, kind);
  }

  Stream<int?> watchAssignedId({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required String operationId,
    required int consentRevision,
    String kind = 'ingredients',
  }) async* {
    _requireAccount(caregiverUid);
    yield* (await _documents(caregiverUid, kind: kind))
        .doc(operationId)
        .snapshots(includeMetadataChanges: true)
        .where(
          (snapshot) =>
              !snapshot.metadata.isFromCache &&
              !snapshot.metadata.hasPendingWrites,
        )
        .map((snapshot) {
          _requireAccount(caregiverUid);
          final data = snapshot.data();
          if (data == null ||
              (data['authorUid'] != null &&
                  data['authorUid'] != caregiverUid) ||
              data['sourceId'] != sourceId ||
              data['consentRevision'] != consentRevision) {
            throw StateError('Caregiver operation scope changed');
          }
          if (data['rejected'] == true) throw const CaregiverDraftRejected();
          final id = data['id'];
          return id is int ? id : int.tryParse(id?.toString() ?? '');
        })
        .distinct();
  }

  Stream<void> watchPending(TypedFamilyMirrorScope scope, String kind) =>
      watchPendingOperations(scope, kind).map((_) {});

  /// Server snapshots of pending operations waiting for a child ID, bounded
  /// by [pendingPageSize] to match the Firestore `request.query.limit <= 50`
  /// list rule. Each snapshot replaces the remembered page; if a page is full,
  /// [WatchedCaregiverOperationInbox] paginates via [pending] so later
  /// operations are never hidden behind stuck ones.
  Stream<({List<QueryDocumentSnapshot<Map<String, dynamic>>> documents})>
  watchPendingOperations(TypedFamilyMirrorScope scope, String kind) =>
      Stream.multi((controller) {
        StreamSubscription<
          ({List<QueryDocumentSnapshot<Map<String, dynamic>>> documents})
        >?
        subscription;
        var cancelled = false;
        controller.onCancel = () {
          cancelled = true;
          return subscription?.cancel();
        };
        () async {
          try {
            final collection = await _documents(
              scope.ownerUid,
              kind: kind,
              expectedFamilyId: scope.familyId,
            );
            if (cancelled || controller.isClosed) return;
            subscription = collection
                .where('sourceId', isEqualTo: scope.sourceId)
                .where('consentRevision', isEqualTo: scope.consentRevision)
                .where('id', isNull: true)
                .orderBy(FieldPath.documentId)
                .limit(pendingPageSize)
                .snapshots(includeMetadataChanges: true)
                .where(
                  (snapshot) =>
                      !snapshot.metadata.isFromCache &&
                      !snapshot.metadata.hasPendingWrites,
                )
                .map((snapshot) => (documents: snapshot.docs))
                .listen(
                  controller.add,
                  onError: controller.addError,
                  onDone: controller.close,
                );
          } catch (error, stack) {
            if (!cancelled && !controller.isClosed) {
              controller.addError(error, stack);
              await controller.close();
            }
          }
        }();
      });

  Stream<QueryDocumentSnapshot<Map<String, dynamic>>> pending({
    required String childUid,
    required String sourceId,
    required int consentRevision,
    String kind = 'ingredients',
    String? expectedFamilyId,
  }) async* {
    _requireAccount(childUid);
    const pageSize = pendingPageSize;
    final query =
        (await _documents(
              childUid,
              kind: kind,
              expectedFamilyId: expectedFamilyId,
            ))
            .where('sourceId', isEqualTo: sourceId)
            .where('consentRevision', isEqualTo: consentRevision)
            .where('id', isNull: true)
            .orderBy(FieldPath.documentId)
            .limit(pageSize);
    String? cursor;
    do {
      _requireAccount(childUid);
      final page = await (cursor == null ? query : query.startAfter([cursor]))
          .get(const GetOptions(source: Source.server));
      for (final document in page.docs) {
        _requireAccount(childUid);
        yield document;
      }
      if (page.docs.length < pageSize) return;
      cursor = page.docs.last.id;
    } while (true);
  }

  Future<void> create({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required String operationId,
    required int consentRevision,
    required String kind,
    required Map<String, Object?> payload,
  }) async {
    final collection = kind == 'ingredient' ? 'ingredients' : kind;
    final document = (await _documents(
      caregiverUid,
      kind: collection,
    )).doc(operationId);
    await firestore.runTransaction((transaction) async {
      _requireAccount(caregiverUid);
      final previous = (await transaction.get(document)).data();
      _requireAccount(caregiverUid);
      final object = <String, Object?>{
        'id': null,
        'authorUid': caregiverUid,
        'consentRevision': consentRevision,
        'kind': collection,
        'sourceId': sourceId,
        'payload': payload,
      };
      if (previous == null) {
        transaction.set(document, object);
      } else {
        // Publication replaces the draft payload with the captured Drift row.
        if (previous['authorUid'] == null &&
            previous['sourceId'] == sourceId &&
            previous['kind'] == object['kind'] &&
            previous['consentRevision'] == consentRevision &&
            previous['deleted'] == false &&
            previous['id'] is String) {
          return;
        }
        final pendingShape = {...previous, 'id': null}..remove('rejected');
        if (!const DeepCollectionEquality().equals(pendingShape, object)) {
          throw StateError('Caregiver operation ID already in use');
        }
        if (previous['rejected'] == true) throw const CaregiverDraftRejected();
      }
    });
    _requireAccount(caregiverUid);
  }

  Future<int> createAndWaitForId({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required String mirrorId,
    required int consentRevision,
    required String kind,
    required Map<String, Object?> payload,
    Duration confirmationTimeout = const Duration(minutes: 2),
    Future<void>? cancelled,
  }) async {
    final elapsed = kDebugMode ? (Stopwatch()..start()) : null;
    await create(
      caregiverUid: caregiverUid,
      childUid: childUid,
      sourceId: sourceId,
      operationId: mirrorId,
      consentRevision: consentRevision,
      kind: kind,
      payload: payload,
    );
    final uploadMs = elapsed?.elapsedMilliseconds;
    final updates = StreamIterator(
      watchAssignedId(
        caregiverUid: caregiverUid,
        childUid: childUid,
        sourceId: sourceId,
        operationId: mirrorId,
        consentRevision: consentRevision,
        kind: kind == 'ingredient' ? 'ingredients' : kind,
      ).timeout(confirmationTimeout).where((id) => id != null).cast<int>(),
    );
    try {
      final next = updates.moveNext();
      final available = cancelled == null
          ? await next
          : await Future.any([next, cancelled.then((_) => false)]);
      if (!available) throw StateError('Caregiver write scope changed');
      if (elapsed != null && uploadMs != null) {
        debugPrint(
          'Caregiver draft $kind upload=${uploadMs}ms '
          'child confirmation=${elapsed.elapsedMilliseconds - uploadMs}ms',
        );
      }
      return updates.current;
    } finally {
      await updates.cancel();
    }
  }

  Future<void> bindLocalId({
    required String childUid,
    required String sourceId,
    required String operationId,
    required int consentRevision,
    required int localId,
    String kind = 'ingredients',
    String? expectedFamilyId,
    String? deviceLease,
  }) async {
    if (localId < 1) throw ArgumentError.value(localId, 'localId');
    final document = (await _documents(
      childUid,
      kind: kind,
      expectedFamilyId: expectedFamilyId,
    )).doc(operationId);
    final familyId = document.parent.parent!.parent.parent!.id;
    await firestore.runTransaction((transaction) async {
      _requireAccount(childUid);
      final current = (await transaction.get(document)).data();
      final grant = (await transaction.get(
        familyPublicationGrant(firestore, familyId, sourceId),
      )).data();
      _requireAccount(childUid);
      if (current == null ||
          current['sourceId'] != sourceId ||
          current['consentRevision'] != consentRevision) {
        throw StateError('Caregiver operation scope changed');
      }
      final grantLease = grant?['deviceLease'];
      if (grant?['phase'] == 'transferring') {
        throw StateError('Family mirror transfer in progress');
      }
      if (grantLease != deviceLease) {
        throw StateError('Typed mirror publisher lease changed');
      }
      final id = current['id'];
      if (id == localId || id == '$localId') return;
      if (id != null) throw StateError('Caregiver operation already bound');
      transaction.update(document, {
        'id': localId,
        if (grantLease is String) 'deviceLease': deviceLease,
      });
    });
    _requireAccount(childUid);
  }

  Future<void> rejectDraft({
    required TypedFamilyMirrorScope scope,
    required CaregiverDomainOperation operation,
  }) async {
    final childUid = scope.ownerUid;
    final kind = operation.kind == 'ingredient'
        ? 'ingredients'
        : operation.kind;
    final document = (await _documents(
      childUid,
      kind: kind,
      expectedFamilyId: scope.familyId,
    )).doc(operation.operationId);
    final familyId = document.parent.parent!.parent.parent!.id;
    await firestore.runTransaction((transaction) async {
      _requireAccount(childUid);
      final data = (await transaction.get(document)).data();
      final grant = (await transaction.get(
        familyPublicationGrant(firestore, familyId, scope.sourceId),
      )).data();
      _requireAccount(childUid);
      if (data == null ||
          data['sourceId'] != scope.sourceId ||
          data['consentRevision'] != scope.consentRevision ||
          data['authorUid'] != operation.authorUid) {
        throw StateError('Caregiver operation scope changed');
      }
      final grantLease = grant?['deviceLease'];
      if (grant?['phase'] == 'transferring') {
        throw StateError('Family mirror transfer in progress');
      }
      if (grantLease != scope.deviceLease) {
        throw StateError('Typed mirror publisher lease changed');
      }
      if (!data.containsKey('id') || data['id'] != null) return;
      transaction.update(document, {
        'id': FieldValue.delete(),
        'rejected': true,
        if (grantLease is String) 'deviceLease': scope.deviceLease,
      });
    });
  }

  /// Server read by the child. The rules deny it when the author no longer
  /// manages the child, so a denial returns null instead of throwing.
  Future<Map<String, dynamic>?> readForChild({
    required String childUid,
    required String sourceId,
    required String operationId,
    String kind = 'ingredients',
    String? expectedFamilyId,
  }) async {
    _requireAccount(childUid);
    try {
      final snapshot = await (await _documents(
        childUid,
        kind: kind,
        expectedFamilyId: expectedFamilyId,
      )).doc(operationId).get(const GetOptions(source: Source.server));
      _requireAccount(childUid);
      final data = snapshot.data();
      return data?['sourceId'] == sourceId ? data : null;
    } on FirebaseException catch (error) {
      if (error.code == 'permission-denied') return null;
      rethrow;
    }
  }

  void _requireAccount(String expectedUid) {
    if (currentUid() != expectedUid) throw StateError('Family account changed');
  }

  Future<bool> isActiveChildScope(TypedFamilyMirrorScope scope) async {
    _requireAccount(scope.ownerUid);
    final familyId = await readFamilyEntryScope(firestore, scope.ownerUid);
    if (scope.familyId != familyId) {
      throw StateError('Caregiver operation family changed');
    }
    final source = await familyMirrorSource(
      firestore,
      familyId,
    ).get(const GetOptions(source: Source.server));
    _requireAccount(scope.ownerUid);
    if (source.metadata.isFromCache ||
        source.metadata.hasPendingWrites ||
        source.data()?['ownerUid'] != scope.ownerUid ||
        source.data()?['sourceId'] != scope.sourceId)
      return false;
    final snapshot = await familyPublicationGrant(
      firestore,
      familyId,
      scope.sourceId,
    ).get(const GetOptions(source: Source.server));
    _requireAccount(scope.ownerUid);
    final grant = snapshot.data();
    return !snapshot.metadata.isFromCache &&
        !snapshot.metadata.hasPendingWrites &&
        grant?['enabled'] == true &&
        grant?['phase'] != 'transferring' &&
        grant?['consentRevision'] == scope.consentRevision &&
        grant?['deviceLease'] == scope.deviceLease;
  }
}

/// Child-side inbox over [FirestoreCaregiverDomainWrites].
final class FirestoreCaregiverOperationInbox
    implements CaregiverDomainOperationInbox {
  const FirestoreCaregiverOperationInbox(this.writes);

  final FirestoreCaregiverDomainWrites writes;

  @override
  Stream<CaregiverDomainOperation> pending(
    TypedFamilyMirrorScope scope,
  ) async* {
    if (!await writes.isActiveChildScope(scope)) return;
    for (final kind in FirestoreCaregiverDomainWrites.typedDraftKinds) {
      await for (final document in writes.pending(
        childUid: scope.ownerUid,
        sourceId: scope.sourceId,
        consentRevision: scope.consentRevision,
        kind: kind,
        expectedFamilyId: scope.familyId,
      )) {
        final operation = caregiverDomainOperationFromData(
          document.id,
          document.data(),
        );
        if (operation != null) yield operation;
      }
    }
  }

  @override
  Future<CaregiverDomainOperation?> authorize(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) async {
    if (!await writes.isActiveChildScope(scope)) return null;
    final data = await writes.readForChild(
      childUid: scope.ownerUid,
      sourceId: scope.sourceId,
      operationId: operation.operationId,
      kind: operation.kind == 'ingredient' ? 'ingredients' : operation.kind,
      expectedFamilyId: scope.familyId,
    );
    return data == null || !await writes.isActiveChildScope(scope)
        ? null
        : caregiverDomainOperationFromData(operation.operationId, data);
  }

  @override
  Future<void> reject(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) => writes.rejectDraft(scope: scope, operation: operation);

  @override
  Future<void> bind(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
    int id,
  ) async {
    await writes.bindLocalId(
      childUid: scope.ownerUid,
      sourceId: scope.sourceId,
      operationId: operation.operationId,
      kind: operation.kind == 'ingredient' ? 'ingredients' : operation.kind,
      consentRevision: scope.consentRevision,
      localId: id,
      expectedFamilyId: scope.familyId,
      deviceLease: scope.deviceLease,
    );
  }
}

/// Child-side inbox fed by the server snapshots of the pending-operation
/// watches, so listing does not poll Firestore. Authorization, binding and
/// rejection still reread or write each operation on the server.
final class WatchedCaregiverOperationInbox
    implements CaregiverDomainOperationInbox {
  WatchedCaregiverOperationInbox(this.writes)
    : _remote = FirestoreCaregiverOperationInbox(writes);

  final FirestoreCaregiverDomainWrites writes;
  final FirestoreCaregiverOperationInbox _remote;
  TypedFamilyMirrorScope? _scope;
  final _pages = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};

  /// One stream per kind. Each server snapshot replaces the remembered page
  /// and then emits, so the listener can wake the receiver.
  Iterable<Stream<void>> watch(TypedFamilyMirrorScope scope) {
    _scope = scope;
    _pages.clear();
    return [
      for (final kind in FirestoreCaregiverDomainWrites.typedDraftKinds)
        writes.watchPendingOperations(scope, kind).map((page) {
          if (identical(_scope, scope)) _pages[kind] = page.documents;
        }),
    ];
  }

  @override
  Stream<CaregiverDomainOperation> pending(
    TypedFamilyMirrorScope scope,
  ) async* {
    final watched = _scope;
    if (watched == null || !_sameScope(watched, scope)) return;
    for (final kind in FirestoreCaregiverDomainWrites.typedDraftKinds) {
      final page = _pages[kind];
      if (page == null) continue;
      if (page.length >= FirestoreCaregiverDomainWrites.pendingPageSize) {
        if (!await writes.isActiveChildScope(scope)) return;
        await for (final document in writes.pending(
          childUid: scope.ownerUid,
          sourceId: scope.sourceId,
          consentRevision: scope.consentRevision,
          kind: kind,
          expectedFamilyId: scope.familyId,
        )) {
          final operation = caregiverDomainOperationFromData(
            document.id,
            document.data(),
          );
          if (operation != null) yield operation;
        }
        continue;
      }
      for (final document in List.of(page)) {
        final operation = caregiverDomainOperationFromData(
          document.id,
          document.data(),
        );
        if (operation != null) yield operation;
      }
    }
  }

  static bool _sameScope(TypedFamilyMirrorScope a, TypedFamilyMirrorScope b) =>
      a.ownerUid == b.ownerUid &&
      a.sourceId == b.sourceId &&
      a.consentRevision == b.consentRevision &&
      a.familyId == b.familyId &&
      a.deviceLease == b.deviceLease;

  @override
  Future<CaregiverDomainOperation?> authorize(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) => _remote.authorize(scope, operation);

  @override
  Future<void> reject(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) => _remote.reject(scope, operation);

  @override
  Future<void> bind(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
    int id,
  ) => _remote.bind(scope, operation, id);
}

/// Malformed documents return null and are never applied.
CaregiverDomainOperation? caregiverDomainOperationFromData(
  String operationId,
  Map<String, dynamic> data,
) {
  final id = data['id'];
  final authorUid = data['authorUid'];
  final consentRevision = data['consentRevision'];
  final kind = data['kind'];
  final payload = data['payload'];
  if (data['rejected'] == true ||
      (id != null && id is! int) ||
      authorUid is! String ||
      consentRevision is! int ||
      kind is! String ||
      payload is! Map) {
    return null;
  }
  return CaregiverDomainOperation(
    operationId: operationId,
    authorUid: authorUid,
    consentRevision: consentRevision,
    kind: kind == 'ingredients' ? 'ingredient' : kind,
    payload: {
      for (final entry in payload.entries)
        if (entry.key is String) entry.key as String: entry.value,
    },
    id: id as int?,
  );
}
