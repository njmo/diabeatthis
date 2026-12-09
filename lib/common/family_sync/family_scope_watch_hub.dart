import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Shares only observation signals within one provider container. A replayed
/// snapshot is never an authorization to read or write remote data.
final familyScopeWatchHubProvider = Provider<FamilyScopeWatchHub>((ref) {
  final hub = FamilyScopeWatchHub();
  ref.onDispose(hub.dispose);
  return hub;
});

typedef _Snapshot = DocumentSnapshot<Map<String, dynamic>>;

class FamilyScopeWatchHub {
  final _byFirestore =
      Map<FirebaseFirestore, Map<String, _SharedDocumentWatch>>.identity();
  bool _disposed = false;

  Stream<_Snapshot> watch(
    FirebaseFirestore firestore,
    DocumentReference<Map<String, dynamic>> document, {
    required String uid,
  }) => Stream.multi((listener) {
    if (_disposed) {
      listener.close();
      return;
    }
    final documents = _byFirestore.putIfAbsent(firestore, () => {});
    final path = '$uid|${document.path}';
    void evict(_SharedDocumentWatch watch) {
      if (!identical(documents[path], watch)) return;
      documents.remove(path);
      if (documents.isEmpty && identical(_byFirestore[firestore], documents)) {
        _byFirestore.remove(firestore);
      }
    }

    final shared = documents.putIfAbsent(
      path,
      () => _SharedDocumentWatch(document, evict),
    );
    final latest = shared.latest;
    shared.listeners++;
    final subscription = shared.events.stream.listen(
      listener.add,
      onError: listener.addError,
      onDone: listener.close,
    );
    if (latest != null) listener.add(latest);
    shared.start();
    listener.onCancel = () async {
      shared.listeners--;
      final last = shared.listeners == 0;
      if (last) evict(shared);
      await subscription.cancel();
      if (last) await shared.close();
    };
  });

  void dispose() {
    _disposed = true;
    for (final documents in _byFirestore.values) {
      for (final shared in documents.values) {
        unawaited(shared.close());
      }
    }
    _byFirestore.clear();
  }
}

class _SharedDocumentWatch {
  _SharedDocumentWatch(this.document, this.evict);
  final void Function(_SharedDocumentWatch) evict;
  final DocumentReference<Map<String, dynamic>> document;
  final events = StreamController<_Snapshot>.broadcast();
  _Snapshot? latest;
  int listeners = 0;
  StreamSubscription<_Snapshot>? _subscription;
  bool _closed = false;
  void start() {
    if (_closed || _subscription != null) return;
    _subscription = document
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (_closed) return;
            // Do not replay stale/pending snapshots to newly attached consumers.
            latest =
                !snapshot.metadata.isFromCache &&
                    !snapshot.metadata.hasPendingWrites
                ? snapshot
                : null;
            events.add(snapshot);
          },
          onError: (Object error, StackTrace stack) {
            if (_closed) return;
            latest = null;
            evict(this);
            events.addError(error, stack);
            unawaited(close());
          },
          onDone: () {
            if (_closed) return;
            evict(this);
            unawaited(close());
          },
        );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    latest = null;
    await _subscription?.cancel();
    await events.close();
  }
}
