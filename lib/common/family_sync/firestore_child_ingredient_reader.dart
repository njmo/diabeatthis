import 'package:cloud_firestore/cloud_firestore.dart';

import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';

typedef IngredientMirrorRow = Map<String, dynamic>;

/// Ingredient reads served from the managing caregiver's child mirror.
abstract interface class ChildIngredientReader {
  Future<IngredientMirrorRow?> signal(String caregiverUid);
  Future<IngredientMirrorRow?> metadata();
  Future<IngredientMirrorRow?> entity(String kind, Object id);
  Future<List<IngredientMirrorRow>> prefix(String prefix, {String? after});
  Future<List<IngredientMirrorRow>> portions(
    int id, {
    required int limit,
    bool includeDeleted = false,
  });
  Future<List<IngredientMirrorRow>> shortcuts({required int limit});
}

class FirestoreChildIngredientReader implements ChildIngredientReader {
  FirestoreChildIngredientReader.published(
    this.firestore,
    this.childUid,
    ({String source, int revision}) scope, {
    required this.memberUid,
  }) : _publishedScope = scope;

  final FirebaseFirestore firestore;
  final String memberUid;
  final String childUid;
  final ({String source, int revision}) _publishedScope;
  static const _server = GetOptions(source: Source.server);

  @override
  Future<IngredientMirrorRow?> signal(String caregiverUid) async {
    final familyId = await readFamilyEntryScope(firestore, caregiverUid);
    final signal = (await familyMirrorSource(
      firestore,
      familyId,
    ).get(_server)).data();
    final scope = _publishedScope;
    if (signal?['sourceId'] != scope.source ||
        signal?['ownerUid'] != childUid ||
        await metadata() == null) {
      throw StateError('The published ingredient scope changed');
    }
    return signal;
  }

  @override
  Future<IngredientMirrorRow?> metadata() async {
    final scope = _publishedScope;
    final familyId = await readFamilyEntryScope(firestore, memberUid);
    final grant = (await familyPublicationGrant(
      firestore,
      familyId,
      scope.source,
    ).get(_server)).data();
    if (grant?['enabled'] != true ||
        grant?['consentRevision'] != scope.revision) {
      return null;
    }
    return {'sourceId': scope.source, 'quickTreatmentEditable': true};
  }

  @override
  Future<IngredientMirrorRow?> entity(String kind, Object id) async {
    final rows = await _read(
      (await _collection(kind)).where('id', isEqualTo: '$id').limit(2),
    );
    if (rows.length > 1) {
      throw StateError('Published ingredient record is ambiguous');
    }
    return rows.firstOrNull;
  }

  @override
  Future<List<IngredientMirrorRow>> prefix(
    String prefix, {
    String? after,
  }) async {
    final query = (await _collection('ingredients'))
        .where('ingredientSearchPrefixes', arrayContains: prefix)
        .orderBy(FieldPath.documentId)
        .limit(40);
    return _read(after == null ? query : query.startAfter([after]));
  }

  @override
  Future<List<IngredientMirrorRow>> portions(
    int id, {
    required int limit,
    bool includeDeleted = false,
  }) async {
    final query = (await _collection(
      'ingredientPortions',
    )).where('payload.ingredient_id', isEqualTo: id);
    return _read(query.limit(limit));
  }

  @override
  Future<List<IngredientMirrorRow>> shortcuts({required int limit}) async =>
      _read((await _collection('quickLowTreatmentItems')).limit(limit));

  Future<Query<IngredientMirrorRow>> _collection(String kind) async {
    final scope = _publishedScope;
    return familyEntries(
          firestore,
          await readFamilyEntryScope(firestore, memberUid),
          kind,
        )
        .where('kind', isEqualTo: kind)
        .where('sourceId', isEqualTo: scope.source)
        .where('consentRevision', isEqualTo: scope.revision)
        .where('deleted', isEqualTo: false);
  }

  Future<List<IngredientMirrorRow>> _read(
    Query<IngredientMirrorRow> query,
  ) async => [
    for (final doc in (await query.get(_server)).docs)
      {...doc.data(), 'documentId': doc.id},
  ];
}
