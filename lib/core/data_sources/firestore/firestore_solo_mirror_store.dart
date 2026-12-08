import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../common/family_sync/solo_mirror_snapshot.dart';
import 'family_membership_path.dart';

/// Owner-only immutable snapshot storage. All network reads are server-only.
class FirestoreSoloMirrorStore implements SoloMirrorStore {
  const FirestoreSoloMirrorStore(this.firestore);

  final FirebaseFirestore firestore;
  static const _server = GetOptions(source: Source.server);
  static const _pageSize = 200;
  static const staleStagingAge = Duration(days: 7);

  CollectionReference<Map<String, dynamic>> _generations(String uid) =>
      _head(uid).collection('generations');

  DocumentReference<Map<String, dynamic>> _generation(String uid, String id) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('Invalid solo generation');
    }
    return _generations(uid).doc(id);
  }

  DocumentReference<Map<String, dynamic>> _head(String uid) {
    if (uid.isEmpty || uid.contains('/')) throw ArgumentError('Invalid uid');
    return firestore.doc('soloMirrors/$uid');
  }

  CollectionReference<Map<String, dynamic>> _records(
    String uid,
    String generation,
  ) => _generation(uid, generation).collection('records');

  @override
  Future<bool> hasNoMembership(String uid) async {
    final membership = await firestore
        .doc(familyMembershipPath(uid))
        .get(_server);
    _requireFresh(membership.metadata);
    return !membership.exists;
  }

  @override
  Future<SoloMirrorHead?> readHead(String uid) async {
    final doc = await _head(uid).get(_server);
    _requireFresh(doc.metadata);
    return doc.exists ? SoloMirrorHead.fromMap(doc.data()!) : null;
  }

  @override
  Future<void> publish({
    required String uid,
    required SoloMirrorHead? expected,
    required CapturedSoloMirrorSnapshot snapshot,
    required Future<bool> Function() permitted,
  }) async {
    final head = snapshot.head;
    final records = snapshot.records;
    if (!await permitted()) throw StateError('Solo backup scope changed');
    final marker = _generation(uid, head.generationId);
    await marker.set({
      'state': 'staging',
      'createdAt': FieldValue.serverTimestamp(),
    });
    final collection = _records(uid, head.generationId);
    var batch = firestore.batch();
    var batchCount = 0;
    var batchBytes = 0;
    Future<void> flush() async {
      if (batchCount == 0) return;
      if (!await permitted()) throw StateError('Solo backup scope changed');
      await batch.commit();
      batch = firestore.batch();
      batchCount = 0;
      batchBytes = 0;
    }

    for (final record in records) {
      final data = record.toMap();
      final size = utf8.encode(jsonEncode(data)).length + 512;
      if (batchCount >= _pageSize || batchBytes + size > 3 * 1024 * 1024) {
        await flush();
      }
      batch.set(collection.doc(record.documentId), data);
      batchCount++;
      batchBytes += size;
    }
    await flush();
    // Each batch has been acknowledged by Firestore. A failed batch exits
    // before publication, and rules forbid mutation of published generations.
    // The final transaction checks that staging is still available and atomically
    // publishes the immutable captured manifest; no full re-download is needed.
    await firestore.runTransaction((transaction) async {
      if (!await permitted()) throw StateError('Solo backup scope changed');
      final current = await transaction.get(_head(uid));
      _requireFresh(current.metadata);
      final actual = current.exists
          ? SoloMirrorHead.fromMap(current.data()!)
          : null;
      if (expected == null ? actual != null : !expected.matches(actual)) {
        throw StateError('Solo backup changed on another device');
      }
      final staging = await transaction.get(marker);
      _requireFresh(staging.metadata);
      if (!staging.exists || staging.data()?['state'] != 'staging') {
        throw StateError('Solo generation is no longer available');
      }
      if (!await permitted()) throw StateError('Solo backup scope changed');
      transaction.update(marker, {'state': 'published'});
      transaction.set(_head(uid), head.toMap());
    });
  }

  @override
  Future<SoloMirrorCleanupResult> deleteSnapshot({
    required String uid,
    required SoloMirrorHead? expected,
    required Future<bool> Function() permitted,
  }) async {
    await firestore.runTransaction((transaction) async {
      if (!await permitted()) throw StateError('Solo backup scope changed');
      final current = await transaction.get(_head(uid));
      _requireFresh(current.metadata);
      final actual = current.exists
          ? SoloMirrorHead.fromMap(current.data()!)
          : null;
      if (expected == null ? actual != null : !expected.matches(actual)) {
        throw StateError('Solo backup changed; check again');
      }
      if (actual != null) {
        final marker = _generation(uid, actual.generationId);
        final snap = await transaction.get(marker);
        _requireFresh(snap.metadata);
        if (!snap.exists || snap.data()?['state'] != 'published') {
          throw StateError('Solo backup generation not confirmed');
        }
        // The marker and head change in the same transaction. A new backup
        // must compare against the old head and cannot republish this marker.
        if (!await permitted()) throw StateError('Solo backup scope changed');
        transaction.update(marker, {'state': 'deleting'});
        transaction.delete(_head(uid));
      }
    });
    final cleanup = await cleanupInactive(uid: uid, permitted: permitted);
    try {
      if (!await permitted()) throw StateError('Solo backup scope changed');
      return SoloMirrorCleanupResult(
        recentStagingCount: cleanup.recentStagingCount,
        failedGenerationCount: cleanup.failedGenerationCount,
        scanFailed: cleanup.scanFailed,
        activeHeadAfterDelete: await readHead(uid) != null,
      );
    } catch (_) {
      return SoloMirrorCleanupResult(
        recentStagingCount: cleanup.recentStagingCount,
        failedGenerationCount: cleanup.failedGenerationCount,
        scanFailed: true,
      );
    }
  }

  @override
  Future<SoloMirrorCleanupResult> cleanupInactive({
    required String uid,
    String? activeGenerationId,
    required Future<bool> Function() permitted,
  }) async {
    var recent = 0;
    var failed = 0;
    var scanFailed = false;
    try {
      final base = _generations(
        uid,
      ).orderBy(FieldPath.documentId).limit(_pageSize);
      DocumentSnapshot<Map<String, dynamic>>? cursor;
      while (true) {
        if (!await permitted()) throw StateError('Solo backup scope changed');
        final page =
            await (cursor == null ? base : base.startAfterDocument(cursor)).get(
              _server,
            );
        _requireFresh(page.metadata);
        for (final doc in page.docs) {
          try {
            _requireFresh(doc.metadata);
            final data = doc.data();
            // Only skip, never delete from a list snapshot: the known active
            // generation can become inactive during cleanup, and a recent
            // staging generation can become published. Both are safe to retain
            // until a later cleanup. Every actual claim still uses a transaction.
            if (doc.id == activeGenerationId && data['state'] == 'published') {
              continue;
            }
            if (data['state'] == 'staging' && _isRecentStaging(data)) {
              recent++;
              continue;
            }
            final disposition = await _claimForCleanup(uid, doc.id, permitted);
            if (disposition == _CleanupDisposition.recent) recent++;
            if (disposition == _CleanupDisposition.claimed) {
              await _deleteClaimed(uid, doc.id, permitted);
            }
          } catch (_) {
            failed++;
          }
        }
        if (page.docs.length < _pageSize) break;
        cursor = page.docs.last;
      }
    } catch (_) {
      scanFailed = true;
    }
    return SoloMirrorCleanupResult(
      recentStagingCount: recent,
      failedGenerationCount: failed,
      scanFailed: scanFailed,
    );
  }

  Future<_CleanupDisposition> _claimForCleanup(
    String uid,
    String generationId,
    Future<bool> Function() permitted,
  ) => firestore.runTransaction((transaction) async {
    if (!await permitted()) throw StateError('Solo backup scope changed');
    final head = await transaction.get(_head(uid));
    _requireFresh(head.metadata);
    if (head.exists &&
        SoloMirrorHead.fromMap(head.data()!).generationId == generationId) {
      return _CleanupDisposition.active;
    }
    final ref = _generation(uid, generationId);
    final marker = await transaction.get(ref);
    _requireFresh(marker.metadata);
    if (!marker.exists) return _CleanupDisposition.absent;
    final data = marker.data()!;
    final state = data['state'];
    if (state == 'deleting') return _CleanupDisposition.claimed;
    if (state == 'staging') {
      if (_isRecentStaging(data)) {
        return _CleanupDisposition.recent;
      }
      // The server rules also enforce this timeout with request.time, so a
      // fast client clock cannot cause premature cleanup.
    } else if (state != 'published') {
      throw const FormatException('Invalid generation state');
    }
    if (!await permitted()) throw StateError('Solo backup scope changed');
    transaction.update(ref, {'state': 'deleting'});
    return _CleanupDisposition.claimed;
  });

  static bool _isRecentStaging(Map<String, dynamic> data) {
    final timestamp = data['createdAt'];
    if (timestamp is! Timestamp) {
      throw const FormatException('Invalid generation marker');
    }
    return DateTime.now().difference(timestamp.toDate()) <= staleStagingAge;
  }

  Future<void> _deleteClaimed(
    String uid,
    String generationId,
    Future<bool> Function() permitted,
  ) async {
    // Once claimed, server rules prevent publishing this generation or adding
    // records. Cleanup can be resumed after a crash without exposing a
    // partially removed snapshot as an active head.
    final query = _records(
      uid,
      generationId,
    ).orderBy(FieldPath.documentId).limit(_pageSize);
    while (true) {
      if (!await permitted()) throw StateError('Solo backup scope changed');
      final page = await query.get(_server);
      _requireFresh(page.metadata);
      if (page.docs.isEmpty) break;
      final batch = firestore.batch();
      for (final doc in page.docs) {
        _requireFresh(doc.metadata);
        batch.delete(doc.reference);
      }
      await batch.commit();
    }
    if (!await permitted()) throw StateError('Solo backup scope changed');
    await _generation(uid, generationId).delete();
  }

  @override
  Future<List<SoloMirrorRecord>> download({
    required String uid,
    required SoloMirrorHead head,
    required Future<bool> Function() permitted,
  }) async {
    final base = _records(
      uid,
      head.generationId,
    ).orderBy(FieldPath.documentId).limit(_pageSize);
    final records = <SoloMirrorRecord>[];
    DocumentSnapshot<Map<String, dynamic>>? cursor;
    while (true) {
      if (!await permitted()) throw StateError('Solo backup scope changed');
      final page =
          await (cursor == null ? base : base.startAfterDocument(cursor)).get(
            _server,
          );
      _requireFresh(page.metadata);
      for (final doc in page.docs) {
        _requireFresh(doc.metadata);
        records.add(SoloMirrorRecord.fromMap(doc.id, doc.data()));
      }
      if (records.length > head.recordCount) {
        throw const FormatException('Unexpected solo backup records');
      }
      if (page.docs.length < _pageSize) break;
      cursor = page.docs.last;
    }
    return records;
  }

  static void _requireFresh(SnapshotMetadata metadata) {
    if (metadata.isFromCache || metadata.hasPendingWrites) {
      throw StateError('Solo backup requires confirmed server data');
    }
  }
}

enum _CleanupDisposition { active, absent, recent, claimed }
