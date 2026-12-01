import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/activity_catalog_reader.dart';
import '../../domain/model/activity.dart';
import 'firestore_family_entry_paths.dart';

typedef FirestoreActivityCatalogPage = ({
  List<Activity> items,
  ({String name, int id})? next,
});

typedef PublishedActivity = ({
  Activity activity,
  String mirrorId,
  String? changeToken,
});

class FirestoreActivityCatalogReader implements ActivityCatalogReader {
  FirestoreActivityCatalogReader.published(
    FirebaseFirestore firestore, {
    required String familyId,
    required this.source,
    required this.consentRevision,
    required this.isCurrentScope,
  }) : _entities = familyEntries(firestore, familyId, 'activities');

  final CollectionReference<Map<String, dynamic>> _entities;
  final String source;
  final int consentRevision;
  final bool Function() isCurrentScope;

  Query<Map<String, dynamic>> get _visibleActivities => _entities
      .where('kind', isEqualTo: 'activities')
      .where('deleted', isEqualTo: false)
      .where('sourceId', isEqualTo: source)
      .where('consentRevision', isEqualTo: consentRevision);

  @override
  Stream<List<Activity>> watchActivityCatalog({required int limit}) =>
      watchPage(limit: limit).map((page) => page.items);

  Stream<FirestoreActivityCatalogPage> watchPage({
    required int limit,
    ({String name, int id})? after,
  }) async* {
    RangeError.checkValueInInterval(
      limit,
      1,
      ActivityCatalogReader.maxPageSize,
    );
    _requireScope();
    final ordered = _visibleActivities
        .orderBy('payload.name')
        .orderBy('payload.id');
    final query =
        (after == null ? ordered : ordered.startAfter([after.name, after.id]))
            .limit(limit);
    await for (final snapshot in query.snapshots(
      includeMetadataChanges: true,
    )) {
      _requireScope();
      // Authorize this listener against the server before exposing its cache.
      if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
        continue;
      }
      final items = snapshot.docs.map((doc) => _decode(doc.data())).toList();
      yield (
        items: items,
        next: items.length == limit
            ? (name: items.last.name, id: items.last.id)
            : null,
      );
    }
  }

  @override
  Stream<Activity?> watchActivity(int id) =>
      watchPublishedActivity(id).map((record) => record?.activity);

  Stream<PublishedActivity?> watchPublishedActivity(int id) async* {
    if (id < 1) throw ArgumentError.value(id, 'id');
    _requireScope();
    final query = _visibleActivities
        .where('payload.id', isEqualTo: id)
        .limit(1);
    await for (final snapshot in query.snapshots(
      includeMetadataChanges: true,
    )) {
      _requireScope();
      if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
        continue;
      }
      final record = snapshot.docs.firstOrNull;
      final data = record?.data();
      yield record == null || data == null
          ? null
          : (
              activity: _decode(data),
              mirrorId: record.id,
              changeToken: data['changeToken'] as String?,
            );
    }
  }

  void _requireScope() {
    if (!isCurrentScope()) throw StateError('Activity catalog scope changed');
  }

  static Activity _decode(Map<String, dynamic> record) {
    final payload = record['payload'] as Map<String, dynamic>;
    return Activity(
      id: payload['id'] as int,
      name: payload['name'] as String,
      percentagePre: payload['percentage_pre'] as int,
      percentagePost: payload['percentage_post'] as int,
      durationMinutes: payload['duration_minutes'] as int?,
    );
  }
}
