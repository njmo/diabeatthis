import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import 'typed_family_mirror_dispatcher.dart';

/// A rejection known to be specific to this record version.
final class TypedMirrorRecordRejected implements Exception {
  const TypedMirrorRecordRejected();
}

/// Publishes records sequentially. The transport completes only after the
/// server commits the change and must enforce the scope on every write.
class TypedFamilyMirrorPublisher implements TypedFamilyMirrorUiPublisher {
  TypedFamilyMirrorPublisher({required this.store, required this.publish});

  final TypedFamilyMirrorStore store;
  final Future<void> Function(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change, {
    required Future<bool> Function() permitted,
  })
  publish;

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
      Future<bool> canDispatch() async =>
          run == _run &&
          (permitted == null || await permitted()) &&
          run == _run;

      (TypedMirrorRecordRejected, StackTrace)? rejection;
      while (await canDispatch()) {
        final batch = await store.pending(scope, limit: 1);
        if (batch.isEmpty || !await canDispatch()) break;
        final change = batch.single;
        try {
          await publish(scope, change, permitted: canDispatch);
        } on TypedMirrorRecordRejected catch (error, stack) {
          if (!await canDispatch()) return;
          await store.reject(scope, change);
          rejection ??= (error, stack);
          continue;
        }
        // A paused run must leave its durable work for the next generation.
        if (!await canDispatch()) return;
        await store.acknowledge(scope, change);
      }
      if (rejection case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
    _tail = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }
}
