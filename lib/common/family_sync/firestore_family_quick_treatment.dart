import 'package:cloud_firestore/cloud_firestore.dart';

typedef FamilyQuickTreatmentSettings = ({
  int revision,
  List<Map<String, Object?>> items,
});

class FirestoreFamilyQuickTreatment {
  const FirestoreFamilyQuickTreatment(this.firestore, this.familyId);

  final FirebaseFirestore firestore;
  final String familyId;

  DocumentReference<Map<String, dynamic>> get _document =>
      firestore.doc('families/$familyId/treatmentSettings/quickItems');

  Stream<FamilyQuickTreatmentSettings?> watch(String source) => _document
      .snapshots(includeMetadataChanges: true)
      .where(
        (snapshot) =>
            !snapshot.metadata.isFromCache &&
            !snapshot.metadata.hasPendingWrites,
      )
      .map((snapshot) => _decode(snapshot.data(), source));

  Future<FamilyQuickTreatmentSettings?> read(String source) async => _decode(
    (await _document.get(const GetOptions(source: Source.server))).data(),
    source,
  );

  FamilyQuickTreatmentSettings? _decode(
    Map<String, dynamic>? data,
    String source,
  ) {
    if (data == null || data['sourceId'] != source) return null;
    return (
      revision: data['revision'] as int,
      items: (data['items'] as List)
          .map((item) => Map<String, Object?>.from(item as Map))
          .toList(),
    );
  }

  Future<void> save({
    required String source,
    required int expectedRevision,
    required List<Map<String, Object?>> items,
    required bool Function() isCurrent,
    required Future<bool> Function() hasConsent,
  }) => firestore.runTransaction((tx) async {
    if (!isCurrent() || !await hasConsent() || !isCurrent()) {
      throw StateError('Family changed');
    }
    final previous = (await tx.get(_document)).data();
    final revision = previous?['sourceId'] == source
        ? previous!['revision'] as int
        : 0;
    if (revision != expectedRevision ||
        !isCurrent() ||
        !await hasConsent() ||
        !isCurrent()) {
      throw StateError('Quick treatment settings changed');
    }
    tx.set(_document, {
      'sourceId': source,
      'revision': revision + 1,
      'items': items,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  });
}
