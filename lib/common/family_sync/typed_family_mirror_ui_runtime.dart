import 'dart:async';

import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import 'mirrored_database.dart';
import 'typed_family_mirror_dispatcher.dart';

/// Owned by the UI container. Periodic wakes see SQLite changes committed by
/// other connections, including foreground work while the UI was suspended.
final class TypedFamilyMirrorUiRuntime implements MirrorPublication {
  TypedFamilyMirrorUiRuntime({
    required this._publisher,
    required this._readScope,
    required this._onError,
    this._reconcileConsent,
    this._receiveOperations,
    this._watchOperations,
    this._pollInterval = const Duration(seconds: 15),
  });

  final TypedFamilyMirrorUiPublisher _publisher;
  final Future<TypedFamilyMirrorScope?> Function(String uid) _readScope;
  final void Function(String, Object, StackTrace) _onError;
  final Duration _pollInterval;
  final Future<void> Function(String uid, bool Function() stillVisible)?
  _reconcileConsent;

  /// Applies caregiver operations before publishing, so the rows they create
  /// leave in the same run. A failure here never blocks publication.
  final Future<void> Function(
    TypedFamilyMirrorScope scope, {
    required Future<bool> Function() permitted,
  })?
  _receiveOperations;
  final Iterable<Stream<void>> Function(TypedFamilyMirrorScope scope)?
  _watchOperations;

  Timer? _poll;
  TypedFamilyMirrorScope? _watchedScope;
  final _operationSubscriptions = <StreamSubscription<void>>[];
  String? _uid;
  int _generation = 0;
  bool _disposed = false;
  bool _running = false;
  bool _wakePending = false;

  @override
  void cancelPendingRun() {
    _generation++;
    _stopWatchingOperations();
    _wakePending = false;
    _publisher.pause();
  }

  /// A null account suspends publication until the UI is eligible again.
  void setVisibleAccount(String? uid) {
    if (_disposed || uid == _uid) return;
    _generation++;
    _poll?.cancel();
    _stopWatchingOperations();
    _wakePending = false;
    if (_uid != null) _publisher.pause();
    _uid = uid;
    if (uid == null) return;

    _poll = Timer.periodic(_pollInterval, (_) => requestSync());
    requestSync();
  }

  @override
  void requestSync() {
    final uid = _uid;
    if (uid == null) return;
    if (_running) {
      _wakePending = true;
      return;
    }
    _running = true;
    unawaited(_flush(uid, _generation));
  }

  Future<void> _flush(String uid, int generation) async {
    try {
      bool stillVisible() => generation == _generation && uid == _uid;
      try {
        await _reconcileConsent?.call(uid, stillVisible);
      } catch (error, stack) {
        if (stillVisible()) _onError('reconcile consent', error, stack);
      }
      if (!stillVisible()) return;
      final scope = await _readScope(uid);
      if (!stillVisible()) return;
      if (scope == null || scope.ownerUid != uid) {
        _stopWatchingOperations();
        return;
      }
      _ensureOperationWatch(scope);
      Future<bool> permitted() async {
        if (generation != _generation) return false;
        final current = await _readScope(uid);
        return generation == _generation &&
            current?.ownerUid == scope.ownerUid &&
            current?.sourceId == scope.sourceId &&
            current?.familyId == scope.familyId &&
            current?.consentRevision == scope.consentRevision;
      }

      final receive = _receiveOperations;
      if (receive != null) {
        try {
          await receive(scope, permitted: permitted);
        } catch (error, stack) {
          if (stillVisible()) _onError('receive caregiver drafts', error, stack);
        }
      }
      try {
        await _publisher.flush(scope, permitted: permitted);
      } catch (error, stack) {
        if (stillVisible()) _onError('publish records', error, stack);
      }
    } catch (error, stack) {
      if (generation == _generation) {
        _onError('prepare publication scope', error, stack);
      }
    } finally {
      _running = false;
      if (_wakePending) {
        _wakePending = false;
        requestSync();
      }
    }
  }

  void _ensureOperationWatch(TypedFamilyMirrorScope scope) {
    final watch = _watchOperations;
    if (watch == null) return;
    final previous = _watchedScope;
    if (previous?.ownerUid == scope.ownerUid &&
        previous?.sourceId == scope.sourceId &&
        previous?.familyId == scope.familyId &&
        previous?.consentRevision == scope.consentRevision) {
      return;
    }
    _stopWatchingOperations();
    _watchedScope = scope;
    for (final stream in watch(scope)) {
      _operationSubscriptions.add(
        stream.listen(
          (_) {
            if (identical(_watchedScope, scope)) requestSync();
          },
          onError: (Object error, StackTrace stack) {
            if (!identical(_watchedScope, scope)) return;
            _stopWatchingOperations();
            _onError('watch caregiver drafts', error, stack);
          },
          onDone: () {
            if (identical(_watchedScope, scope)) _stopWatchingOperations();
          },
        ),
      );
    }
  }

  void _stopWatchingOperations() {
    _watchedScope = null;
    for (final subscription in _operationSubscriptions) {
      unawaited(subscription.cancel());
    }
    _operationSubscriptions.clear();
  }

  void dispose() {
    setVisibleAccount(null);
    _disposed = true;
  }
}
