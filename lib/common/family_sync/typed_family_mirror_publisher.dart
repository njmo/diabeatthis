import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import 'typed_family_mirror_dispatcher.dart';

/// A rejection known to be specific to this record version.
final class TypedMirrorRecordRejected implements Exception {
  const TypedMirrorRecordRejected();
}

/// Publishes bounded groups of upserts; deletion proofs remain individually
/// serialized. Every ACK follows a confirmed server commit.
class TypedFamilyMirrorPublisher implements TypedFamilyMirrorUiPublisher {
  TypedFamilyMirrorPublisher({
    required this.store,
    required this.publish,
    this.publishBatch,
    this.ownerConsented,
  });

  final TypedFamilyMirrorStore store;
  final Future<void> Function(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change, {
    required Future<bool> Function() permitted,
  })
  publish;
  final Future<void> Function(
    TypedFamilyMirrorScope scope,
    List<TypedFamilyMirrorChange> changes, {
    required Future<bool> Function() permitted,
  })?
  publishBatch;

  /// Health data leaves the phone only with the owner's cloud consent; without
  /// it changes stay queued locally and are sent once consent is given.
  final Future<bool> Function(String ownerUid)? ownerConsented;
  static const batchSize = 25;

  Future<void> _tail = Future.value();
  int _run = 0;

  /// Stops dispatching more records. An already dispatched write may finish.
  @override
  void pause() => _run++;

  @override
  Future<void> flush(
    TypedFamilyMirrorScope scope, {
    Future<bool> Function()? permitted,
  }) {
    final run = _run;
    final work = _tail.then((_) async {
      // Consent is rechecked before every write, so withdrawal stops a run.
      Future<bool> canDispatch() async =>
          run == _run &&
          (permitted == null || await permitted()) &&
          (ownerConsented == null || await ownerConsented!(scope.ownerUid)) &&
          run == _run;

      (TypedMirrorRecordRejected, StackTrace)? rejection;
      while (await canDispatch()) {
        final batch = await store.pending(
          scope,
          limit: publishBatch == null ? 1 : batchSize,
        );
        if (batch.isEmpty || !await canDispatch()) break;
        final group = batch.first.deleted || publishBatch == null
            ? <TypedFamilyMirrorChange>[batch.first]
            : batch.takeWhile((change) => !change.deleted).toList();
        if (group.length > 1) {
          try {
            await publishBatch!(scope, group, permitted: canDispatch);
            if (!await canDispatch()) return;
            await store.acknowledgeBatch(scope, group);
            continue;
          } on TypedMirrorRecordRejected {
            // The entire group failed atomically. Isolate only invalid rows;
            // permission, transport and scope errors must propagate unchanged.
          }
        }
        for (final change in group) {
          if (!await canDispatch()) return;
          try {
            await publish(scope, change, permitted: canDispatch);
          } on TypedMirrorRecordRejected catch (error, stack) {
            if (!await canDispatch()) return;
            await store.reject(scope, change);
            rejection ??= (error, stack);
            continue;
          }
          if (!await canDispatch()) return;
          await store.acknowledge(scope, change);
        }
      }
      if (rejection case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
    _tail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }
}
