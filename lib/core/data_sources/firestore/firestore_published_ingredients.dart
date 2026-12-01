import 'package:cloud_firestore/cloud_firestore.dart';

import 'firestore_family_entry_paths.dart';

class FirestorePublishedIngredients {
  const FirestorePublishedIngredients(
    this.firestore, {
    required this.child,
    required this.memberUid,
    required this.source,
    required this.isCurrent,
  });

  final FirebaseFirestore firestore;
  final String child;
  final String memberUid;
  final String source;
  final bool Function() isCurrent;
  static const _server = GetOptions(source: Source.server);
  static const _pageSize = 100;

  Future<List<Map<String, dynamic>>> readCatalog({
    void Function(DocumentReference<Map<String, dynamic>>, int?)? observeGrant,
    void Function(
      Query<Map<String, dynamic>>,
      QuerySnapshot<Map<String, dynamic>>,
    )?
    observePage,
  }) async {
    _requireCurrent();
    final familyId = await readFamilyEntryScope(firestore, memberUid);
    final grant = familyPublicationGrant(firestore, familyId, source);
    final revision = await _readConsent(grant, observeGrant: observeGrant);
    final collections = await Future.wait([
      _readKind(familyId, 'ingredients', revision, observePage),
      _readKind(familyId, 'ingredientOrigins', revision, observePage),
    ]);
    if (await _readConsent(grant) != revision) {
      throw StateError('Ingredient catalog consent changed');
    }
    _requireCurrent();
    return collections.expand((rows) => rows).toList();
  }

  Future<Map<String, dynamic>?> readIngredient(int id) async {
    _requireCurrent();
    final familyId = await readFamilyEntryScope(firestore, memberUid);
    final grant = familyPublicationGrant(firestore, familyId, source);
    final revision = await _readConsent(grant);
    final ingredients = await _collection(
      familyId,
      'ingredients',
      revision,
    ).where('payload.id', isEqualTo: id).limit(2).get(_server);
    if (await _readConsent(grant) != revision || ingredients.size > 1) {
      throw StateError('Ingredient changed during read');
    }
    return ingredients.docs.firstOrNull?.data();
  }

  Future<int> _readConsent(
    DocumentReference<Map<String, dynamic>> grant, {
    void Function(DocumentReference<Map<String, dynamic>>, int?)? observeGrant,
  }) async {
    final data = (await grant.get(_server)).data();
    _requireCurrent();
    final revision = activeRevision(data);
    observeGrant?.call(grant, revision);
    if (revision == null) {
      throw StateError('Ingredient catalog consent unavailable');
    }
    return revision;
  }

  static int? activeRevision(Map<String, dynamic>? data) {
    final revision = data?['consentRevision'];
    return data?['enabled'] == true && revision is int && revision > 0
        ? revision
        : null;
  }

  Future<List<Map<String, dynamic>>> _readKind(
    String familyId,
    String kind,
    int revision,
    void Function(
      Query<Map<String, dynamic>>,
      QuerySnapshot<Map<String, dynamic>>,
    )?
    observePage,
  ) async {
    final base = _collection(
      familyId,
      kind,
      revision,
    ).orderBy(FieldPath.documentId).limit(_pageSize);
    final rows = <Map<String, dynamic>>[];
    String? after;
    while (true) {
      _requireCurrent();
      final query = after == null ? base : base.startAfter([after]);
      final snapshot = await query.get(_server);
      _requireCurrent();
      observePage?.call(query, snapshot);
      rows.addAll(snapshot.docs.map((doc) => doc.data()));
      if (snapshot.size < _pageSize) return rows;
      after = snapshot.docs.last.id;
    }
  }

  Query<Map<String, dynamic>> _collection(
    String familyId,
    String kind,
    int revision,
  ) => familyEntries(firestore, familyId, kind)
      .where('kind', isEqualTo: kind)
      .where('sourceId', isEqualTo: source)
      .where('consentRevision', isEqualTo: revision)
      .where('deleted', isEqualTo: false);

  void _requireCurrent() {
    if (!isCurrent()) throw StateError('Ingredient catalog scope changed');
  }
}
