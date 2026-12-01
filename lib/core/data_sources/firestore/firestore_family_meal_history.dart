import 'package:cloud_firestore/cloud_firestore.dart';

import 'firestore_family_entry_paths.dart';

class FamilyMealHistoryScopeChanged implements Exception {
  const FamilyMealHistoryScopeChanged();
}

/// Reads published meals for the signed-in managing caregiver.
class FirestoreFamilyMealHistory {
  const FirestoreFamilyMealHistory(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  static const _server = GetOptions(source: Source.server);

  Future<int> _activeConsent(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    final data = (await ref.get(_server)).data();
    final revision = data?['consentRevision'];
    if (data?['enabled'] != true || revision is! int || revision < 1) {
      throw StateError('Family publication consent unavailable');
    }
    return revision;
  }

  Future<Map<String, dynamic>?> read({
    required String account,
    required String query,
    required String? category,
    required String? cursor,
    void Function(Query<Map<String, dynamic>>)? observeFirstPage,
    void Function(DocumentReference<Map<String, dynamic>>)? observeGrant,
  }) async {
    void requireCurrent() {
      if (currentUid() != account) throw StateError('Family account changed');
    }

    requireCurrent();
    final familyId = await readFamilyEntryScope(firestore, account);
    final signal = await familyMirrorSource(firestore, familyId).get(_server);
    requireCurrent();
    final scope = signal.data();
    if (scope == null) {
      return {
        'ownerUid': null,
        'sourceId': null,
        'sequence': 0,
        'historyReady': false,
        'records': <Object>[],
        'nextCursor': null,
      };
    }
    final owner = scope['ownerUid'] as String;
    final source = scope['sourceId'] as String;
    final grant = familyPublicationGrant(firestore, familyId, source);
    observeGrant?.call(grant);
    final revision = await _activeConsent(grant);
    final prefix = 'published/$owner/$source/$revision/';
    if (cursor != null && !cursor.startsWith(prefix)) {
      throw const FamilyMealHistoryScopeChanged();
    }

    var headers = familyEntries(firestore, familyId, 'meals')
        .where('kind', isEqualTo: 'meals')
        .where('sourceId', isEqualTo: source)
        .where('consentRevision', isEqualTo: revision)
        .where('deleted', isEqualTo: false)
        .orderBy('sortKey', descending: true);
    if (category != null) {
      headers = headers.where('payload.category', isEqualTo: category);
    }
    if (cursor != null) {
      headers = headers.startAfter([cursor.substring(prefix.length)]);
    }

    final normalized = query.trim().toLowerCase();
    final limit = normalized.isEmpty ? 10 : 49;
    final request = headers.limit(limit + 1);
    final snapshot = await request.get(_server);
    requireCurrent();
    final currentScope = (await signal.reference.get(_server)).data();
    final currentRevision = await _activeConsent(grant);
    requireCurrent();
    if (currentScope?['ownerUid'] != owner ||
        currentScope?['sourceId'] != source ||
        currentRevision != revision) {
      throw const FamilyMealHistoryScopeChanged();
    }
    if (cursor == null) observeFirstPage?.call(request);

    final records = <Map<String, dynamic>>[];
    String? nextCursor;
    for (
      var index = 0;
      index < snapshot.docs.length && index < limit;
      index++
    ) {
      final record = snapshot.docs[index].data();
      final payload = record['payload'] as Map;
      if ((payload['name'] as String).toLowerCase().contains(normalized)) {
        records.add(record);
      }
      if (records.length == 10 || index + 1 == limit) {
        if (snapshot.docs.length > index + 1) {
          nextCursor = '$prefix${record['sortKey']}';
        }
        break;
      }
    }

    return {
      'ownerUid': owner,
      'sourceId': source,
      'sequence': scope['sequence'],
      'historyReady': true,
      'records': records,
      'nextCursor': nextCursor,
    };
  }
}
