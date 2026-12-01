import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_published_dashboard_meals.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('moves the live tail subscription when the active page boundary moves', () async {
    final firestore = _DashboardFirestore();
    final meals = FirestorePublishedDashboardMeals(
      firestore,
      child: 'child',
      memberUid: 'caregiver',
      source: 'source',
      isCurrent: () => true,
    );
    final updates = <List<Meal>>[];
    final initialPage = Completer<List<Meal>>();
    final shiftedPage = Completer<List<Meal>>();
    final subscription = meals
        .watch(DateTime(2026, 12, 1))
        .listen((value) {
          updates.add(value);
          if (value.length == 202 && value.first.id == 1 && !initialPage.isCompleted) {
            initialPage.complete(value);
          }
          if (value.length == 203 && value.first.id == 0 && !shiftedPage.isCompleted) {
            shiftedPage.complete(value);
          }
        });
    addTearDown(() async {
      await subscription.cancel();
      await firestore.close();
    });

    await firestore.grantListenerReady.future;
    firestore.grantEvents.add(
      _DocumentSnapshot({'enabled': true, 'consentRevision': 1}),
    );

    final atHead = firestore.pageStreams.singleWhere(
      (stream) => stream.sortField == 'payload.planned_at' && stream.cursor == null,
    );
    final byDay = firestore.pageStreams.singleWhere(
      (stream) => stream.sortField == 'payload.planned_day',
    );
    final unfinished = firestore.pageStreams.singleWhere(
      (stream) => stream.sortField == null,
    );
    byDay.emit(const []);
    unfinished.emit(const []);
    atHead.emit(_documents(1, 200));

    final oldTail = firestore.pageStreams.singleWhere(
      (stream) => stream.sortField == 'payload.planned_at' && stream.cursor == 'meal-200',
    );
    oldTail.emit(_documents(201, 202));
    final first = await initialPage.future;
    expect(first.map((meal) => meal.id), containsAllInOrder([1, 200, 201, 202]));

    // A new earlier document shifts the first page's last document from
    // meal-200 to meal-199; the old tail must be replaced with that cursor.
    atHead.emit(_documents(0, 199));
    await Future<void>.delayed(Duration.zero);
    final newTail = firestore.pageStreams.singleWhere(
      (stream) => stream.sortField == 'payload.planned_at' && stream.cursor == 'meal-199',
    );
    expect(oldTail.cancelled, isTrue);
    newTail.emit(_documents(200, 202));

    final shifted = await shiftedPage.future;
    expect(shifted.map((meal) => meal.id), List<int>.generate(203, (i) => i));
    expect(updates.last, shifted);
  });
}

List<QueryDocumentSnapshot<Map<String, dynamic>>> _documents(int first, int last) => [
  for (var id = first; id <= last; id++)
    _QueryDocumentSnapshot(
      'meal-${id.toString().padLeft(3, '0')}',
      {
        'payload': {
          'id': id,
          'name': 'Meal $id',
          'status': 'planned',
          'purpose': 'meal',
          'planned_at': DateTime(2026, 12, 1).millisecondsSinceEpoch,
        },
      },
    ),
];

final class _DashboardFirestore extends Fake implements FirebaseFirestore {
  final grantListenerReady = Completer<void>();
  final grantEvents = StreamController<DocumentSnapshot<Map<String, dynamic>>>(
    sync: true,
    onListen: () {},
  );
  final pageStreams = <_PageStream>[];

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _DashboardDocumentReference(this, path);

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _DashboardCollection(this, path);

  Stream<DocumentSnapshot<Map<String, dynamic>>> grantSnapshots() {
    if (!grantListenerReady.isCompleted) grantListenerReady.complete();
    return grantEvents.stream;
  }

  Future<void> close() async {
    await grantEvents.close();
    for (final stream in pageStreams) {
      if (!stream.controller.isClosed) await stream.controller.close();
    }
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
final class _DashboardDocumentReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _DashboardDocumentReference(this.firestore, this.path);

  final _DashboardFirestore firestore;
  @override
  final String path;

  @override
  String get id => path.split('/').last;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    expect(path, 'users/caregiver/family/current');
    expect(options?.source, Source.server);
    return _DocumentSnapshot({'familyId': 'family'});
  }

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    expect(path, 'families/family/typedMirrorControls/source');
    return firestore.grantSnapshots();
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
final class _DashboardCollection extends _DashboardQuery
    implements CollectionReference<Map<String, dynamic>> {
  _DashboardCollection(super.firestore, super.path);

  @override
  String get id => path.split('/').last;

  @override
  DocumentReference<Map<String, dynamic>>? get parent => null;
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _DashboardQuery extends Fake implements Query<Map<String, dynamic>> {
  _DashboardQuery(this.firestore, this.path, {this.filters = const {}, this.cursor});

  final _DashboardFirestore firestore;
  final String path;
  final Map<String, Object?> filters;
  final String? cursor;

  String? get sortField => filters.containsKey('payload.planned_at')
      ? 'payload.planned_at'
      : filters.containsKey('payload.planned_day')
      ? 'payload.planned_day'
      : null;

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) => _DashboardQuery(
    firestore,
    path,
    filters: {
      ...filters,
      field as String: isEqualTo ?? isGreaterThanOrEqualTo ?? whereIn,
    },
    cursor: cursor,
  );

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Query<Map<String, dynamic>> startAfterDocument(DocumentSnapshot documentSnapshot) =>
      _DashboardQuery(firestore, path, filters: filters, cursor: documentSnapshot.id);

  @override
  Stream<QuerySnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    final stream = _PageStream(sortField, cursor);
    firestore.pageStreams.add(stream);
    return stream.controller.stream;
  }
}

final class _PageStream {
  _PageStream(this.sortField, this.cursor) {
    controller = StreamController<QuerySnapshot<Map<String, dynamic>>>(
      sync: true,
      onCancel: () => cancelled = true,
    );
  }

  final String? sortField;
  final String? cursor;
  late final StreamController<QuerySnapshot<Map<String, dynamic>>> controller;
  var cancelled = false;

  void emit(List<QueryDocumentSnapshot<Map<String, dynamic>>> documents) =>
      controller.add(_QuerySnapshot(documents));
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
final class _DocumentSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  _DocumentSnapshot(this.value);

  final Map<String, dynamic> value;

  @override
  String get id => 'grant';
  @override
  bool get exists => true;
  @override
  Map<String, dynamic> data() => value;
  @override
  SnapshotMetadata get metadata => _SnapshotMetadata();
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
final class _QueryDocumentSnapshot extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  _QueryDocumentSnapshot(this.id, this.value);

  @override
  final String id;
  final Map<String, dynamic> value;

  @override
  bool get exists => true;
  @override
  Map<String, dynamic> data() => value;
  @override
  SnapshotMetadata get metadata => _SnapshotMetadata();
  @override
  dynamic get(Object field) => field.toString().split('.').fold<dynamic>(value, (current, key) => (current as Map)[key]);
}

final class _QuerySnapshot extends Fake
    implements QuerySnapshot<Map<String, dynamic>> {
  _QuerySnapshot(this.docs);

  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  @override
  int get size => docs.length;
  @override
  SnapshotMetadata get metadata => _SnapshotMetadata();
}

final class _SnapshotMetadata extends Fake implements SnapshotMetadata {
  @override
  bool get hasPendingWrites => false;
  @override
  bool get isFromCache => false;
}
