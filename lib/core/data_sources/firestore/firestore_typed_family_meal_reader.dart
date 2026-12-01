import 'package:cloud_firestore/cloud_firestore.dart';

import 'firestore_family_entry_paths.dart';

enum TypedFamilyMirrorProbeKind { meals, activityLogs, activityOccurrences }

/// Reads domain records in the isolated typed-mirror emulator.
class FirestoreTypedFamilyMealReader {
  FirestoreTypedFamilyMealReader(this.firestore, this.currentUid) {
    final settings = firestore.settings;
    if (!firestore.app.options.projectId.startsWith('demo-') ||
        settings.sslEnabled != false ||
        settings.host == null) {
      throw ArgumentError('Typed meal reader requires a Firestore emulator');
    }
  }

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  Stream<Map<String, dynamic>?> watchMeal({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required int mealId,
  }) => watchRecord(
    caregiverUid: caregiverUid,
    childUid: childUid,
    sourceId: sourceId,
    kind: TypedFamilyMirrorProbeKind.meals,
    id: mealId,
  );

  Stream<Map<String, dynamic>?> watchRecord({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required TypedFamilyMirrorProbeKind kind,
    required int id,
    String? mirrorId,
  }) async* {
    if (currentUid() != caregiverUid) {
      throw StateError('Family account changed');
    }
    if (childUid.isEmpty ||
        childUid.contains('/') ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(sourceId) ||
        id <= 0 ||
        (mirrorId != null &&
            !RegExp(r'^draft_[A-Za-z0-9]{20}$').hasMatch(mirrorId))) {
      throw ArgumentError('Invalid typed mirror record address');
    }
    final record = familyEntries(
      firestore,
      await readFamilyEntryScope(firestore, caregiverUid),
      kind.name,
    ).doc('${mirrorId ?? id}');
    await for (final snapshot in record.snapshots(
      includeMetadataChanges: true,
    )) {
      if (currentUid() != caregiverUid) {
        throw StateError('Family account changed');
      }
      if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
        continue;
      }
      final data = snapshot.data();
      if (data == null ||
          data['sourceId'] != sourceId ||
          data['deleted'] == true ||
          data['id']?.toString() != '$id' ||
          data['publisherEpoch'] == null) {
        yield null;
      } else {
        yield Map<String, dynamic>.from(data['payload'] as Map);
      }
    }
  }
}
