import 'dart:async';

import '../../core/drift/family_sync/typed_family_mirror_store.dart';
import 'mirrored_database.dart';
import 'typed_family_mirror_dispatcher.dart';

/// Publishes local records and receives caregiver operations for one account.
///
/// Caregiver operations are received only when their server watch reports a
/// change, when the account or scope becomes current, or on a retry after a
/// failure: nothing polls Firestore. Local wakes ([requestSync], the optional
/// [pollInterval] and SQLite change notifications) only publish queued local
/// records, which costs no network while the queue is empty. The UI polls to
/// see SQLite changes committed by other connections; the foreground service
/// passes no interval and wakes the runtime on the AAPS data rhythm instead.
final class TypedFamilyMirrorUiRuntime implements MirrorPublication {
  TypedFamilyMirrorUiRuntime({
    required this._publisher,
    required this._readScope,
    required this._onError,
    this._reconcileConsent,
    this._receiveOperations,
    this._watchOperations,
    this._onAppOpened,
    this._pollInterval = const Duration(seconds: 15),
    this._retryInitialDelay = const Duration(seconds: 30),
    this._retryMaxDelay = const Duration(minutes: 30),
  });

  final TypedFamilyMirrorUiPublisher _publisher;
  final Future<TypedFamilyMirrorScope?> Function(String uid) _readScope;
  final void Function(String, Object, StackTrace) _onError;

  /// Clears the owner's own retry limits (e.g. transport activation).
  final void Function()? _onAppOpened;
  final Duration? _pollInterval;
  final Duration _retryInitialDelay;
  final Duration _retryMaxDelay;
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
  Timer? _retry;
  Duration? _retryDelay;

  /// Set when caregiver operations may be waiting; cleared by a receive that
  /// completed without a failure.
  bool _receiveDue = false;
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
    _poll = null;
    _cancelRetry();
    _stopWatchingOperations();
    _wakePending = false;
    if (_uid != null) _publisher.pause();
    _uid = uid;
    if (uid == null) return;

    _receiveDue = true;
    final interval = _pollInterval;
    if (interval != null) {
      _poll = Timer.periodic(interval, (_) => requestSync());
    }
    _run();
  }

  /// The user opened the app: retry everything at once, without waiting for
  /// the backoff, and receive from the current watch pages.
  void wakeOnAppOpened() {
    if (_disposed || _uid == null) return;
    _onAppOpened?.call();
    _cancelRetry();
    _receiveDue = true;
    _run();
  }

  /// Wake for a caregiver operation that may be waiting on the server. New
  /// server data is handled at once, even while a failure backs off.
  void requestReceive() {
    _receiveDue = true;
    _run();
  }

  /// A local wake: UI poll, AAPS data rhythm, SQLite changes or an explicit
  /// request. It is skipped while a failure backs off: the pending retry
  /// publishes everything queued, so a persistent failure is not retried on
  /// every wake.
  @override
  void requestSync() {
    if (_retry != null) return;
    _run();
  }

  void _run() {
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
    bool stillVisible() => generation == _generation && uid == _uid;
    var failed = false;
    try {
      try {
        await _reconcileConsent?.call(uid, stillVisible);
      } catch (error, stack) {
        failed = true;
        if (stillVisible()) _onError('reconcile consent', error, stack);
      }
      if (!stillVisible()) return;
      final scope = await _readScope(uid);
      if (!stillVisible()) return;
      if (scope == null || scope.ownerUid != uid) {
        _stopWatchingOperations();
        // Operations may still wait for this account; check again on the
        // backoff schedule (locally, while the scope stays unavailable).
        if (_receiveOperations != null && _receiveDue) failed = true;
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
            current?.consentRevision == scope.consentRevision &&
            current?.deviceLease == scope.deviceLease;
      }

      final receive = _receiveOperations;
      if (receive != null && _receiveDue) {
        _receiveDue = false;
        // A receive that stopped on a denied permission, even briefly, may
        // have left operations behind without a new snapshot to report them.
        var denied = false;
        Future<bool> receivePermitted() async {
          final allowed = await permitted();
          if (!allowed) denied = true;
          return allowed;
        }

        try {
          await receive(scope, permitted: receivePermitted);
          if (denied && stillVisible()) {
            _receiveDue = true;
            failed = true;
          }
        } catch (error, stack) {
          failed = true;
          if (stillVisible()) {
            _receiveDue = true;
            _onError('receive caregiver drafts', error, stack);
          }
        }
      }
      try {
        await _publisher.flush(scope, permitted: permitted);
      } catch (error, stack) {
        failed = true;
        if (stillVisible()) _onError('publish records', error, stack);
      }
    } catch (error, stack) {
      failed = true;
      if (generation == _generation) {
        _onError('prepare publication scope', error, stack);
      }
    } finally {
      _running = false;
      if (stillVisible() && !_disposed) {
        if (failed) {
          _scheduleRetry();
        } else if (!_receiveDue) {
          // This run subscribed again and received everything that was due.
          // A watch that failed during the run keeps its pending retry.
          _cancelRetry();
        }
      }
      if (_wakePending) {
        _wakePending = false;
        _run();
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
        previous?.consentRevision == scope.consentRevision &&
        previous?.deviceLease == scope.deviceLease) {
      return;
    }
    _stopWatchingOperations();
    _watchedScope = scope;
    for (final stream in watch(scope)) {
      _operationSubscriptions.add(
        stream.listen(
          (_) {
            if (identical(_watchedScope, scope)) requestReceive();
          },
          onError: (Object error, StackTrace stack) {
            if (!identical(_watchedScope, scope)) return;
            _stopWatchingOperations();
            _onError('watch caregiver drafts', error, stack);
            _resubscribeLater();
          },
          onDone: () {
            if (!identical(_watchedScope, scope)) return;
            _stopWatchingOperations();
            _resubscribeLater();
          },
        ),
      );
    }
  }

  /// The next run subscribes again; its first server snapshot replays every
  /// operation that arrived while the watch was down.
  void _resubscribeLater() {
    _receiveDue = true;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed || _uid == null || _retry != null) return;
    final previous = _retryDelay;
    final delay = previous == null
        ? _retryInitialDelay
        : previous * 2 > _retryMaxDelay
        ? _retryMaxDelay
        : previous * 2;
    _retryDelay = delay;
    _retry = Timer(delay, () {
      _retry = null;
      _run();
    });
  }

  void _cancelRetry() {
    _retry?.cancel();
    _retry = null;
    _retryDelay = null;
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
