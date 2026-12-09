import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/family_sync/firestore_caregiver_domain_writes.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:flutter_test/flutter_test.dart';

const _scope = TypedFamilyMirrorScope(
  ownerUid: 'child',
  sourceId: 'source',
  consentRevision: 1,
  familyId: 'family',
);

void main() {
  test('lists the watched page without reading the server', () async {
    final writes = _Writes();
    final inbox = WatchedCaregiverOperationInbox(writes);
    final streams = inbox.watch(_scope).toList();
    final events = [for (final stream in streams) stream.listen((_) {})];
    addTearDown(() async {
      for (final event in events) {
        await event.cancel();
      }
    });

    expect(await inbox.pending(_scope).toList(), isEmpty);
    writes.page('meals', [_document('m1', 'meals')]);
    writes.page('activities', [_document('a1', 'activities')]);
    await pumpEventQueue();

    final listed = await inbox.pending(_scope).toList();
    expect(listed.map((operation) => operation.operationId), ['m1', 'a1']);
    expect(writes.serverListings, isEmpty);

    // A later snapshot replaces the page: a bound operation leaves it.
    writes.page('meals', const []);
    await pumpEventQueue();
    expect((await inbox.pending(_scope).toList()).map((op) => op.operationId), [
      'a1',
    ]);
  });

  test('another scope sees nothing from the watched page', () async {
    final writes = _Writes();
    final inbox = WatchedCaregiverOperationInbox(writes);
    final events = [
      for (final stream in inbox.watch(_scope)) stream.listen((_) {}),
    ];
    addTearDown(() async {
      for (final event in events) {
        await event.cancel();
      }
    });
    writes.page('meals', [_document('m1', 'meals')]);
    await pumpEventQueue();

    const otherFamily = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: 'source',
      consentRevision: 1,
      familyId: 'other',
    );
    expect(await inbox.pending(otherFamily).toList(), isEmpty);
    const otherLease = TypedFamilyMirrorScope(
      ownerUid: 'child',
      sourceId: 'source',
      consentRevision: 1,
      familyId: 'family',
      deviceLease: 'replacement',
    );
    expect(await inbox.pending(otherLease).toList(), isEmpty);
  });

  test('lists every pending operation without a page limit', () async {
    final writes = _Writes();
    final inbox = WatchedCaregiverOperationInbox(writes);
    final events = [
      for (final stream in inbox.watch(_scope)) stream.listen((_) {}),
    ];
    addTearDown(() async {
      for (final event in events) {
        await event.cancel();
      }
    });
    // Operations that stay pending must not hide a later one.
    writes.page('meals', [
      for (var i = 0; i < 120; i++) _document('m$i', 'meals'),
    ]);
    await pumpEventQueue();

    final listed = await inbox.pending(_scope).toList();
    expect(listed, hasLength(120));
    expect(listed.last.operationId, 'm119');
    expect(writes.serverListings, isEmpty);
  });
}

_Document _document(String id, String kind) => _Document(id, {
  'id': null,
  'authorUid': 'parent',
  'consentRevision': 1,
  'kind': kind,
  'sourceId': 'source',
  'payload': <String, Object?>{},
});

final class _Writes extends FirestoreCaregiverDomainWrites {
  _Writes() : super(_NoFirestore(), () => 'child');

  final _pages =
      <
        String,
        StreamController<
          ({List<QueryDocumentSnapshot<Map<String, dynamic>>> documents})
        >
      >{};
  final serverListings = <String>[];

  void page(String kind, List<QueryDocumentSnapshot<Map<String, dynamic>>> d) =>
      _pages[kind]!.add((documents: d));

  @override
  Stream<({List<QueryDocumentSnapshot<Map<String, dynamic>>> documents})>
  watchPendingOperations(TypedFamilyMirrorScope scope, String kind) =>
      (_pages[kind] ??= StreamController.broadcast()).stream;

  @override
  Stream<QueryDocumentSnapshot<Map<String, dynamic>>> pending({
    required String childUid,
    required String sourceId,
    required int consentRevision,
    String kind = 'ingredients',
    String? expectedFamilyId,
  }) {
    serverListings.add(kind);
    return const Stream.empty();
  }
}

class _NoFirestore extends Fake implements FirebaseFirestore {}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _Document extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  _Document(this.id, this._data);

  @override
  final String id;
  final Map<String, dynamic> _data;

  @override
  Map<String, dynamic> data() => _data;
}
