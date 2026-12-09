import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../common/family_sync/family_mirror_integration.dart';
import 'family_membership_path.dart';
import 'firestore_family_entry_paths.dart';

class DownloadedMirrorRecord {
  const DownloadedMirrorRecord({
    required this.kind,
    required this.id,
    required this.mirrorId,
    required this.payload,
    this.changeToken,
  });

  final String kind;
  final String id;
  final String mirrorId;
  final Map<String, Object?> payload;
  final String? changeToken;
}

class DownloadedChildMirrorSnapshot {
  const DownloadedChildMirrorSnapshot({
    required this.familyId,
    required this.ownerUid,
    required this.sourceId,
    required this.consentRevision,
    required this.grantEnabled,
    required this.recordsByKind,
    required this.activeWorkflowLockIds,
    this.deviceLease,
    this.leaseCounter,
    this.transferPhase,
    this.executorAssignment,
    this.sourceSequence,
  });

  final String familyId;
  final String ownerUid;
  final String sourceId;
  final int consentRevision;
  final bool grantEnabled;
  final Map<String, List<DownloadedMirrorRecord>> recordsByKind;
  final List<String> activeWorkflowLockIds;
  final String? deviceLease;
  final int? leaseCounter;
  final String? transferPhase;
  final int? executorAssignment;
  final int? sourceSequence;

  int get recordCount =>
      recordsByKind.values.fold(0, (n, rows) => n + rows.length);
}

class FirestoreChildMirrorRestoreDownloader {
  const FirestoreChildMirrorRestoreDownloader(this.firestore);

  final FirebaseFirestore firestore;

  static const int _pageSize = 200;
  static const int _maxAttempts = 3;
  static final RegExp _hex32Pattern = RegExp(r'^[a-f0-9]{32}$');
  static const GetOptions _serverOnly = GetOptions(source: Source.server);

  /// Pobiera komplet nieusuniętych rekordów z families/{familyId}/entries/data/{kind}
  /// wyłącznie z serwera (Source.server, odrzuca isFromCache / hasPendingWrites).
  /// Gdy mirror/source nie istnieje dla rodziny dziecka, zwraca null.
  Future<DownloadedChildMirrorSnapshot?> downloadIfRemoteSourceExists({
    required String childUid,
    required Future<bool> Function() isCurrentScope,
    String? expectedTransferLease,
  }) async {
    await _ensureCurrentScope(isCurrentScope);

    final membershipSnap = await firestore
        .doc(familyMembershipPath(childUid))
        .get(_serverOnly);
    _rejectStaleDoc(membershipSnap, 'family membership');
    await _ensureCurrentScope(isCurrentScope);

    if (!membershipSnap.exists) return null;
    final membership = membershipSnap.data();
    if (membership == null) return null;

    final familyId = membership['familyId'];
    if (familyId is! String || familyId.isEmpty || familyId.contains('/')) {
      return null;
    }

    final role = membership['role'];
    if (role != 'child') {
      throw StateError('Expected child family role, got $role');
    }

    for (var attempt = 0; attempt < _maxAttempts; attempt++) {
      await _ensureCurrentScope(isCurrentScope);

      final initialSource = await _readMirrorSource(
        familyId: familyId,
        childUid: childUid,
      );
      if (initialSource == null) return null;

      final initialGrant = await _readPublicationGrant(
        familyId: familyId,
        sourceId: initialSource.sourceId,
      );
      if (expectedTransferLease != null &&
          (initialGrant.deviceLease != expectedTransferLease ||
              initialGrant.phase != 'transferring')) {
        throw StateError('Restore no longer owns the active transfer');
      }

      final supportsHistoricalKinds = await supportsHistoryProjection(familyId);
      await _ensureCurrentScope(isCurrentScope);
      final recordsByKind = <String, List<DownloadedMirrorRecord>>{};
      final activeWorkflowLockIds = <String>[];

      for (final integration in familyMirrorIntegrations) {
        await _ensureCurrentScope(isCurrentScope);
        if (!supportsHistoricalKinds &&
            familyMirrorTypedOnlyKinds.contains(integration.kind))
          continue;
        final docs = await _downloadKind(
          familyId: familyId,
          kind: integration.kind,
          sourceId: initialSource.sourceId,
          isCurrentScope: isCurrentScope,
        );

        for (final doc in docs) {
          _validateRevision(doc.data(), initialGrant.consentRevision);
        }
        if (integration.kind == 'workflowLocks') {
          for (final doc in docs) {
            final payload = _extractPayload(doc.data());
            if (payload['active'] == 1) {
              activeWorkflowLockIds.add(doc.id);
            }
          }
          continue;
        }

        recordsByKind[integration.kind] = [
          for (final doc in docs) _toRecord(integration.kind, doc),
        ];
      }

      await _ensureCurrentScope(isCurrentScope);

      final finalSource = await _readMirrorSource(
        familyId: familyId,
        childUid: childUid,
      );
      if (finalSource == null) {
        throw StateError('Remote mirror disappeared during download');
      }
      final finalGrant = await _readPublicationGrant(
        familyId: familyId,
        sourceId: finalSource.sourceId,
      );

      final unchanged =
          finalSource.sourceId == initialSource.sourceId &&
          finalSource.sequence == initialSource.sequence &&
          finalGrant.consentRevision == initialGrant.consentRevision &&
          finalGrant.enabled == initialGrant.enabled &&
          finalGrant.deviceLease == initialGrant.deviceLease &&
          finalGrant.leaseCounter == initialGrant.leaseCounter &&
          finalGrant.phase == initialGrant.phase &&
          finalGrant.executorAssignment == initialGrant.executorAssignment;

      if (unchanged) {
        await _ensureCurrentScope(isCurrentScope);
        return DownloadedChildMirrorSnapshot(
          familyId: familyId,
          ownerUid: childUid,
          sourceId: initialSource.sourceId,
          consentRevision: initialGrant.consentRevision,
          grantEnabled: initialGrant.enabled,
          recordsByKind: recordsByKind,
          activeWorkflowLockIds: activeWorkflowLockIds,
          deviceLease: initialGrant.deviceLease,
          leaseCounter: initialGrant.leaseCounter,
          transferPhase: initialGrant.phase,
          executorAssignment: initialGrant.executorAssignment,
          sourceSequence: initialSource.sequence,
        );
      }
      // A frozen transfer should not change. Do not repeat a full read behind
      // the user's back; preserve the durable intent for an explicit retry.
      if (expectedTransferLease != null) break;
    }

    throw StateError('Remote mirror changed during download');
  }

  /// Older deployed rules deny this category path; current rules allow a
  /// verified owner to read even a missing document. Only that compatibility
  /// outcome is optional, not a failure reading an actual history record.
  Future<bool> supportsHistoryProjection(String familyId) async {
    try {
      final capability = await firestore
          .doc('families/$familyId/mirror/stressConsent')
          .get(_serverOnly);
      _rejectStaleDoc(capability, 'history projection capability');
      return true;
    } on FirebaseException catch (error) {
      if (error.code == 'permission-denied') return false;
      rethrow;
    }
  }

  Future<void> _ensureCurrentScope(
    Future<bool> Function() isCurrentScope,
  ) async {
    if (!await isCurrentScope()) {
      throw StateError('Restore scope is no longer current');
    }
  }

  Future<({String sourceId, int? sequence})?> _readMirrorSource({
    required String familyId,
    required String childUid,
  }) async {
    final snap = await familyMirrorSource(firestore, familyId).get(_serverOnly);
    _rejectStaleDoc(snap, 'mirror/source');
    if (!snap.exists) return null;

    final data = snap.data();
    if (data == null) return null;

    final ownerUid = data['ownerUid'];
    if (ownerUid != childUid) {
      throw StateError(
        'Remote mirror ownerUid mismatch: expected $childUid, got $ownerUid',
      );
    }

    final sourceId = data['sourceId'];
    if (sourceId is! String || !_hex32Pattern.hasMatch(sourceId)) {
      throw StateError('Invalid remote mirror sourceId: $sourceId');
    }

    final sequence = data['sequence'];
    return (sourceId: sourceId, sequence: sequence is int ? sequence : null);
  }

  Future<
    ({
      int consentRevision,
      bool enabled,
      String? deviceLease,
      int? leaseCounter,
      String? phase,
      int? executorAssignment,
    })
  >
  _readPublicationGrant({
    required String familyId,
    required String sourceId,
  }) async {
    final snap = await familyPublicationGrant(
      firestore,
      familyId,
      sourceId,
    ).get(_serverOnly);
    _rejectStaleDoc(snap, 'typedMirrorControls/$sourceId');
    if (!snap.exists) {
      throw StateError('Publication grant missing for source $sourceId');
    }

    final data = snap.data() ?? const <String, dynamic>{};
    final consentRevision = data['consentRevision'];
    if (consentRevision is! int || consentRevision < 1) {
      throw StateError('Invalid consentRevision in grant: $consentRevision');
    }
    final enabled = data['enabled'] == true;
    return (
      consentRevision: consentRevision,
      enabled: enabled,
      deviceLease: data['deviceLease'] as String?,
      leaseCounter: data['leaseCounter'] as int?,
      phase: data['phase'] as String?,
      executorAssignment: data['executorAssignment'] as int?,
    );
  }

  // Older consent revisions remain valid for disabled grants and an in-flight
  // reseed. Never import records claiming a revision newer than the grant.
  static void _validateRevision(Map<String, dynamic> data, int revision) {
    final value = data['consentRevision'];
    if (value == null) return; // historical legacy entries
    if (value is! int || value < 1 || value > revision) {
      throw StateError('Mirror record consent revision is invalid');
    }
  }

  /// Lightweight advisory lower bound (up to one count page per kind).
  /// Full snapshot validation takes place only
  /// after the confirmed transfer freeze, before replacing local data.
  Future<int> countRemoteRecords({
    required String familyId,
    required String sourceId,
    required Future<bool> Function() isCurrentScope,
  }) async {
    final history = await supportsHistoryProjection(familyId);
    var total = 0;
    for (final integration in familyMirrorIntegrations) {
      await _ensureCurrentScope(isCurrentScope);
      if (integration.kind == 'workflowLocks' ||
          (!history && familyMirrorTypedOnlyKinds.contains(integration.kind)))
        continue;
      final count =
          (await familyEntries(firestore, familyId, integration.kind)
                  .where('kind', isEqualTo: integration.kind)
                  .where('sourceId', isEqualTo: sourceId)
                  .where('deleted', isEqualTo: false)
                  .limit(_pageSize)
                  .count()
                  .get())
              .count;
      if (count == null) throw StateError('Remote count unavailable');
      total += count;
    }
    await _ensureCurrentScope(isCurrentScope);
    return total;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _downloadKind({
    required String familyId,
    required String kind,
    required String sourceId,
    required Future<bool> Function() isCurrentScope,
  }) async {
    final baseQuery = familyEntries(firestore, familyId, kind)
        .where('kind', isEqualTo: kind)
        .where('sourceId', isEqualTo: sourceId)
        .where('deleted', isEqualTo: false)
        .orderBy(FieldPath.documentId)
        .limit(_pageSize);

    final allDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    DocumentSnapshot<Map<String, dynamic>>? cursor;

    while (true) {
      await _ensureCurrentScope(isCurrentScope);
      final query = cursor == null
          ? baseQuery
          : baseQuery.startAfterDocument(cursor);
      final page = await query.get(_serverOnly);
      if (page.metadata.isFromCache || page.metadata.hasPendingWrites) {
        throw StateError('Refusing cached or pending query for $kind');
      }
      allDocs.addAll(page.docs);
      if (page.docs.length < _pageSize) break;
      cursor = page.docs.last;
    }

    return allDocs;
  }

  DownloadedMirrorRecord _toRecord(
    String kind,
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data();
    final payload = _extractPayload(data);
    final rawId = data['id'] ?? payload['id'] ?? doc.id;
    final changeToken = data['changeToken'];
    return DownloadedMirrorRecord(
      kind: kind,
      id: rawId.toString(),
      mirrorId: doc.id,
      payload: payload,
      changeToken: changeToken is String ? changeToken : null,
    );
  }

  Map<String, Object?> _extractPayload(Map<String, dynamic> data) {
    final rawPayload = data['payload'];
    if (rawPayload is! Map || rawPayload.isEmpty) {
      throw StateError('Mirror record payload is missing');
    }
    return Map<String, Object?>.from(rawPayload);
  }

  void _rejectStaleDoc(
    DocumentSnapshot<Map<String, dynamic>> snap,
    String label,
  ) {
    if (snap.metadata.isFromCache || snap.metadata.hasPendingWrites) {
      throw StateError('Refusing cached or pending $label');
    }
  }
}
