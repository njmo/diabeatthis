import 'dart:async';
import 'dart:io';

import 'package:diabeatthis/common/family_sync/family_scope_watch_hub.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/app/providers/app_lifecycle_state_provider.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_dispatcher.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_ui_provider.dart';
import 'package:diabeatthis/common/family_sync/typed_family_mirror_ui_runtime.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const _interval = Duration(seconds: 15);
const _retry = Duration(seconds: 30);
const _firstScope = TypedFamilyMirrorScope(
  ownerUid: 'first',
  sourceId: 'source',
  consentRevision: 1,
);
const _secondScope = TypedFamilyMirrorScope(
  ownerUid: 'second',
  sourceId: 'source',
  consentRevision: 2,
);

void main() {
  test(
    'failed shared watch is recreated even while another consumer is paused',
    () async {
      final firestore = _WatchFirestore();
      final hub = FamilyScopeWatchHub();
      addTearDown(hub.dispose);
      addTearDown(firestore.close);
      const path = 'users/child/family/current';
      final errors = <Object>[];
      final first = hub
          .watch(firestore, firestore.doc(path), uid: 'child')
          .listen((_) {}, onError: errors.add);
      final second = hub
          .watch(firestore, firestore.doc(path), uid: 'child')
          .listen((_) {}, onError: (_) {});
      second.pause();
      firestore.fail(path);
      await Future<void>.delayed(Duration.zero);
      expect(errors, hasLength(1));
      final values = <Object?>[];
      final retry = hub
          .watch(firestore, firestore.doc(path), uid: 'child')
          .listen((doc) => values.add(doc.data()?['familyId']));
      expect(firestore._document(path).snapshotCalls, 2);
      firestore.emit(path, {'familyId': 'new'});
      await Future<void>.delayed(Duration.zero);
      expect(values, ['new']);
      await first.cancel();
      await second.cancel();
      await retry.cancel();
      expect(firestore.listening(path), false);
    },
  );

  test(
    'scope hub shares a confirmed document watch within one account',
    () async {
      final firestore = _WatchFirestore();
      final hub = FamilyScopeWatchHub();
      addTearDown(hub.dispose);
      addTearDown(firestore.close);
      const path = 'users/child/family/current';
      final first = <Object?>[], second = <Object?>[];
      final a = hub
          .watch(firestore, firestore.doc(path), uid: 'child')
          .listen((data) => first.add(data.data()?['familyId']));
      firestore.emit(path, {'familyId': 'family'});
      await Future<void>.delayed(Duration.zero);
      final b = hub
          .watch(firestore, firestore.doc(path), uid: 'child')
          .listen((data) => second.add(data.data()?['familyId']));
      await Future<void>.delayed(Duration.zero);
      expect(first, ['family']);
      expect(second, ['family']);
      expect(firestore._document(path).snapshotCalls, 1);
      final otherAccount = <Object?>[];
      final c = hub
          .watch(firestore, firestore.doc(path), uid: 'other')
          .listen((data) => otherAccount.add(data.data()?['familyId']));
      await Future<void>.delayed(Duration.zero);
      expect(otherAccount, isEmpty);
      expect(firestore._document(path).snapshotCalls, 2);
      await c.cancel();
      await a.cancel();
      expect(firestore.listening(path), true);
      await b.cancel();
      expect(firestore.listening(path), false);
    },
  );

  test('a server notification wakes the current scope without polling', () {
    fakeAsync((clock) {
      final changes = StreamController<void>.broadcast();
      var receives = 0;
      var watching = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(),
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async {
          expect(await permitted(), isTrue);
          receives++;
        },
        watchOperations: (_) {
          watching++;
          return [changes.stream];
        },
        onError: (_, error, _) => fail(error.toString()),
        pollInterval: _interval,
      );
      runtime.setVisibleAccount('first');
      clock.flushMicrotasks();
      expect(receives, 1);
      changes.add(null);
      clock.flushMicrotasks();
      expect(receives, 2);
      expect(watching, 1);
      runtime.setVisibleAccount(null);
      expect(changes.hasListener, isFalse);
      changes.add(null);
      clock.flushMicrotasks();
      expect(receives, 2);
      runtime.dispose();
      unawaited(changes.close());
      clock.flushMicrotasks();
    });
  });

  test('without polling, local wakes publish but never receive', () {
    fakeAsync((time) {
      final changes = StreamController<void>.broadcast();
      final publisher = _Publisher();
      var receives = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: publisher,
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async => receives++,
        watchOperations: (_) => [changes.stream],
        onError: (_, error, _) => fail(error.toString()),
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(receives, 1);
      expect(publisher.scopes, hasLength(1));

      time.elapse(const Duration(hours: 1));
      expect(time.periodicTimerCount, 0);
      expect(time.pendingTimers, isEmpty);
      expect(publisher.scopes, hasLength(1));

      runtime.requestSync();
      time.flushMicrotasks();
      expect(publisher.scopes, hasLength(2));
      expect(receives, 1);

      changes.add(null);
      time.flushMicrotasks();
      expect(receives, 2);
      runtime.dispose();
      unawaited(changes.close());
      time.flushMicrotasks();
    });
  });

  test(
    'lease change fences the previous dispatch and replaces operation watches',
    () {
      fakeAsync((time) {
        const old = TypedFamilyMirrorScope(
          ownerUid: 'first',
          sourceId: 'source',
          consentRevision: 1,
          familyId: 'family',
          deviceLease: 'old',
        );
        const replacement = TypedFamilyMirrorScope(
          ownerUid: 'first',
          sourceId: 'source',
          consentRevision: 1,
          familyId: 'family',
          deviceLease: 'new',
        );
        var scope = old;
        final watches = <StreamController<void>>[];
        final publisher = _Publisher();
        final runtime = TypedFamilyMirrorUiRuntime(
          publisher: publisher,
          readScope: (_) async => scope,
          receiveOperations: (_, {required permitted}) async {},
          watchOperations: (_) {
            final watch = StreamController<void>.broadcast();
            watches.add(watch);
            return [watch.stream];
          },
          onError: (_, error, _) => fail(error.toString()),
          pollInterval: null,
        );
        runtime.setVisibleAccount('first');
        time.flushMicrotasks();
        final permitted = publisher.permitted.single;
        scope = replacement;
        unawaited(permitted().then((allowed) => expect(allowed, isFalse)));
        time.flushMicrotasks();
        runtime.requestSync();
        time.flushMicrotasks();
        expect(publisher.scopes, [old, replacement]);
        expect(watches, hasLength(2));
        expect(watches.first.hasListener, isFalse);
        expect(watches.last.hasListener, isTrue);
        runtime.dispose();
        for (final watch in watches) {
          unawaited(watch.close());
        }
        time.flushMicrotasks();
      });
    },
  );

  test('a failed receive retries with backoff until it succeeds', () {
    fakeAsync((time) {
      var receives = 0;
      var failures = 2;
      final errors = <String>[];
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(),
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async {
          receives++;
          if (failures-- > 0) throw StateError('Offline');
        },
        onError: (operation, _, _) => errors.add(operation),
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(receives, 1);

      time.elapse(const Duration(seconds: 29));
      expect(receives, 1);
      time.elapse(const Duration(seconds: 1));
      expect(receives, 2);

      // The second failure doubles the delay.
      time.elapse(const Duration(seconds: 59));
      expect(receives, 2);
      time.elapse(const Duration(seconds: 1));
      expect(receives, 3);
      expect(errors, ['receive caregiver drafts', 'receive caregiver drafts']);

      time.elapse(const Duration(hours: 2));
      expect(receives, 3);
      expect(time.pendingTimers, isEmpty);
      runtime.dispose();
    });
  });

  test('a failed watch subscribes again and receives what it missed', () {
    fakeAsync((time) {
      final watches = <StreamController<void>>[];
      var receives = 0;
      final errors = <String>[];
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(),
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async => receives++,
        watchOperations: (_) {
          final watch = StreamController<void>.broadcast();
          watches.add(watch);
          return [watch.stream];
        },
        onError: (operation, _, _) => errors.add(operation),
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(watches, hasLength(1));
      expect(receives, 1);

      watches.single.addError(StateError('Unavailable'));
      time.flushMicrotasks();
      expect(errors, ['watch caregiver drafts']);
      expect(watches.single.hasListener, isFalse);

      time.elapse(const Duration(seconds: 30));
      expect(watches, hasLength(2));
      expect(receives, 2);
      expect(time.pendingTimers, isEmpty);
      runtime.dispose();
      for (final watch in watches) {
        unawaited(watch.close());
      }
      time.flushMicrotasks();
    });
  });

  test('a watch failing during a successful run still subscribes again', () {
    fakeAsync((time) {
      final watches = <StreamController<void>>[];
      final publish = Completer<void>();
      var flushes = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(
          onFlush: (_) async {
            if (++flushes == 1) await publish.future;
          },
        ),
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async {},
        watchOperations: (_) {
          final watch = StreamController<void>.broadcast();
          watches.add(watch);
          return [watch.stream];
        },
        onError: (_, _, _) {},
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(watches, hasLength(1));

      watches.single.addError(StateError('Unavailable'));
      time.flushMicrotasks();
      publish.complete();
      time.flushMicrotasks();

      time.elapse(const Duration(seconds: 30));
      expect(watches, hasLength(2));
      expect(watches.last.hasListener, isTrue);
      runtime.dispose();
      for (final watch in watches) {
        unawaited(watch.close());
      }
      time.flushMicrotasks();
    });
  });

  test('a receive stopped by a lost permission runs again later', () {
    fakeAsync((time) {
      var allowed = true;
      var receives = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(),
        readScope: (_) async => allowed ? _firstScope : null,
        receiveOperations: (_, {required permitted}) async {
          receives++;
          allowed = false;
          expect(await permitted(), isFalse);
        },
        onError: (_, error, _) => fail(error.toString()),
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(receives, 1);

      // Still unavailable at the first retry: it keeps retrying on its own.
      time.elapse(const Duration(seconds: 30));
      expect(receives, 1);
      allowed = true;
      time.elapse(const Duration(seconds: 60));
      expect(receives, 2);
      runtime.dispose();
    });
  });

  test('local wakes wait for the backoff after a failure', () {
    fakeAsync((time) {
      var publishes = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(
          onFlush: (_) async {
            publishes++;
            throw StateError('Offline');
          },
        ),
        readScope: (_) async => _firstScope,
        onError: (_, _, _) {},
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(publishes, 1);

      for (var i = 0; i < 5; i++) {
        time.elapse(const Duration(seconds: 5));
        runtime.requestSync();
        time.flushMicrotasks();
      }
      expect(publishes, 1);

      time.elapse(const Duration(seconds: 5));
      expect(publishes, 2);
      runtime.dispose();
    });
  });

  test('opening the app retries at once despite the backoff', () {
    fakeAsync((time) {
      var publishes = 0;
      var receives = 0;
      var opened = 0;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: _Publisher(
          onFlush: (_) async {
            if (++publishes == 1) throw StateError('Offline');
          },
        ),
        readScope: (_) async => _firstScope,
        receiveOperations: (_, {required permitted}) async => receives++,
        onAppOpened: () => opened++,
        onError: (_, _, _) {},
        pollInterval: null,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(publishes, 1);
      expect(receives, 1);

      runtime.requestSync();
      time.flushMicrotasks();
      expect(publishes, 1, reason: 'A local wake waits for the backoff');

      runtime.wakeOnAppOpened();
      time.flushMicrotasks();
      expect(opened, 1);
      expect(publishes, 2);
      expect(receives, 2);
      expect(time.pendingTimers, isEmpty);
      runtime.dispose();
    });
  });

  test('retries consent reconciliation with publication disabled', () {
    fakeAsync((clock) {
      var attempts = 0;
      var failures = 0;
      final publisher = _Publisher(
        onFlush: (_) async {
          fail('Publication must stay disabled');
        },
      );
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: publisher,
        readScope: (_) async => null,
        onError: (_, _, _) => failures++,
        reconcileConsent: (uid, stillVisible) async {
          expect(uid, 'first');
          expect(stillVisible(), isTrue);
          if (++attempts == 1) throw StateError('Offline');
        },
        pollInterval: _interval,
      );
      runtime.setVisibleAccount('first');
      clock.flushMicrotasks();
      expect(failures, 1);
      // A failure retries on the backoff schedule, not on the next poll.
      clock.elapse(_interval);
      expect(attempts, 1);
      clock.elapse(_retry - _interval);
      expect(attempts, 2);
      expect(failures, 1);
      runtime.dispose();
      clock.elapse(_interval);
      expect(attempts, 2);
    });
  });

  test('failed reconciliation leaves the current publication eligible', () {
    fakeAsync((time) {
      final publisher = _Publisher();
      final failedOperations = <String>[];
      var received = 0;
      TypedFamilyMirrorScope? scope = _firstScope;
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: publisher,
        readScope: (_) async => scope,
        onError: (operation, _, _) => failedOperations.add(operation),
        reconcileConsent: (_, _) async => throw StateError('Offline'),
        receiveOperations: (_, {required permitted}) async {
          if (await permitted()) received++;
        },
        pollInterval: _interval,
      );
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(failedOperations, ['reconcile consent']);
      expect(received, 1);
      expect(publisher.scopes, [_firstScope]);

      scope = null;
      time.elapse(_retry);
      expect(failedOperations, ['reconcile consent', 'reconcile consent']);
      expect(received, 1);
      expect(publisher.scopes, [_firstScope]);
      runtime.dispose();
    });
  });

  test('default UI provider stays dormant without opening SQLite', () {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWith(
          (ref) => throw StateError('Opened database'),
        ),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      typedFamilyMirrorUiRuntimeProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
  });

  for (final service in [false, true]) {
    test('opted-in provider respects lifecycle for service=$service', () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement('''
      UPDATE family_sync_identity
      SET enabled=1, owner_uid='first', source_id='source', enabled_revision=1
      WHERE singleton=1
      ''');
      await db.customStatement(
        'INSERT INTO family_mirror_transport_mode(singleton, typed) VALUES (1, 1)',
      );
      final entered = Completer<void>();
      final publisher = _Publisher(onFlush: (_) async => entered.complete());
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          applicationDeviceModeProvider.overrideWith(
            (_) async => ApplicationDeviceMode.patient,
          ),
          googleAccountProvider.overrideWith(
            (_) => Stream.value(const GoogleAccount(uid: 'first')),
          ),
          typedFamilyMirrorUiPublisherProvider.overrideWithValue(publisher),
          typedMirrorForegroundContainerProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        typedFamilyMirrorUiRuntimeProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      await entered.future.timeout(const Duration(seconds: 5));
      final permit = publisher.permitted.single;
      expect(await permit(), isTrue);
      container
          .read(appLifecycleProvider.notifier)
          .setState(AppLifecycleState.paused);
      expect(await permit(), service);
      await container.pump();
      expect(publisher.pauses, service ? 0 : 1);
      if (service) {
        await db.customStatement('UPDATE family_sync_identity SET enabled=0');
        expect(await permit(), isFalse);
      }
    });
  }

  test(
    'server lease and source changes wake reconciliation but local wakes do not poll',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement(
        "UPDATE family_sync_identity SET owner_uid='first', source_id='source', enabled=1, enabled_revision=1, device_lease='lease' WHERE singleton=1",
      );
      await db.customStatement(
        "INSERT INTO family_mirror_transport_mode(singleton, typed) VALUES(1, 1)",
      );
      await db.customStatement(
        "INSERT INTO typed_family_mirror_destination(singleton, family_id) VALUES(1, 'family')",
      );
      final firestore = _WatchFirestore();
      addTearDown(firestore.close);
      final remote = _WatchRemote(firestore);
      final publisher = _Publisher();
      const config = (
        backend: RemoteDatabaseBackend.firestore,
        publisherEpoch: 'test',
      );
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          applicationDeviceModeProvider.overrideWith(
            (_) async => ApplicationDeviceMode.patient,
          ),
          googleAccountProvider.overrideWith(
            (_) => Stream.value(const GoogleAccount(uid: 'first')),
          ),
          typedFamilyMirrorUiPublisherProvider.overrideWithValue(publisher),
          typedCaregiverOperationInboxProvider.overrideWithValue(null),
          typedMirrorForegroundContainerProvider.overrideWithValue(true),
          remoteDatabaseConfigProvider.overrideWithValue(config),
          remoteDatabaseProvider(config).overrideWithValue(remote),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        typedFamilyMirrorUiRuntimeProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      final runtime = container.read(typedFamilyMirrorUiRuntimeProvider)!;
      const memberPath = 'users/first/family/current';
      const sourcePath = 'families/family/mirror/source';
      const grantPath = 'families/family/typedMirrorControls/source';

      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 200 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(done(), isTrue);
      }

      await until(() => firestore.listening(memberPath));
      firestore.emit(memberPath, {'familyId': 'family'});
      await until(() => firestore.listening(sourcePath));
      expect(firestore.listening(grantPath), isFalse);
      firestore.emit(sourcePath, {
        'ownerUid': 'first',
        'sourceId': 'source',
        'sequence': 1,
      });
      await until(() => firestore.listening(grantPath));
      firestore.emit(grantPath, {
        'sourceId': 'source',
        'deviceLease': 'lease',
        'enabled': true,
        'consentRevision': 1,
      });
      await until(() => publisher.scopes.isNotEmpty && remote.calls > 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final settled = remote.calls;

      // Repeated local writes and ordinary source sequence notifications don't
      // trigger further Firestore grant transactions.
      for (var i = 2; i < 12; i++) {
        runtime.requestSync();
        firestore.emit(sourcePath, {
          'ownerUid': 'first',
          'sourceId': 'source',
          'sequence': i,
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(remote.calls, settled);

      remote.outcome = const ReconcileGrantOutcome.superseded('family');
      firestore.emit(grantPath, {
        'sourceId': 'source',
        'deviceLease': 'new',
        'enabled': true,
        'consentRevision': 1,
      });
      final store = TypedFamilyMirrorStore(db);
      await until(() => remote.calls > settled);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect((await store.readConflictState('first')).state, 'superseded');
      final denied = remote.calls;
      for (var i = 0; i < 10; i++) {
        runtime.requestSync();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(remote.calls, denied);
      expect(await publisher.permitted.first(), isFalse);

      remote.outcome = const ReconcileGrantOutcome.foreignSource(
        familyId: 'family',
        remoteSourceId: 'replacement',
      );
      firestore.emit(sourcePath, {
        'ownerUid': 'first',
        'sourceId': 'replacement',
        'sequence': 0,
      });
      await until(() => remote.calls > denied);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        (await store.readConflictState('first')).remoteSourceId,
        'replacement',
      );

      // Losing a watch does not resubscribe on the next local wake.
      final watchCount = firestore.subscriptions(sourcePath);
      final grantCount = firestore.subscriptions(grantPath);
      expect(firestore.listening(grantPath), isFalse);
      expect(firestore.listening(sourcePath), isTrue);
      firestore.fail(grantPath);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      runtime.requestSync();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(firestore.subscriptions(sourcePath), watchCount);
      expect(firestore.subscriptions(grantPath), grantCount);
      final remoteCalls = remote.calls;
      await store.disableSharing('first');
      await store.clearConflictState('first');
      runtime.requestSync();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(firestore.listening(sourcePath), isFalse);
      expect(remote.calls, remoteCalls);
      expect(await store.hasPendingClosure('first'), isFalse);
    },
  );

  test('live runtime reacquires executor on changed local lease', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      "UPDATE family_sync_identity SET owner_uid='first', source_id='source', device_lease='old', enabled=1, enabled_revision=1",
    );
    await db.customStatement(
      "INSERT OR REPLACE INTO family_mirror_transport_mode(singleton,typed) VALUES(1,1)",
    );
    final publisher = _Publisher();
    final c = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        applicationDeviceModeProvider.overrideWith(
          (_) async => ApplicationDeviceMode.patient,
        ),
        googleAccountProvider.overrideWith(
          (_) => Stream.value(const GoogleAccount(uid: 'first')),
        ),
        typedFamilyMirrorUiPublisherProvider.overrideWithValue(publisher),
      ],
    );
    addTearDown(c.dispose);
    final subscription = c.listen(
      typedFamilyMirrorUiRuntimeProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    await until(() => publisher.scopes.isNotEmpty);
    final old = publisher.scopes.first;
    final previous = old.executorAssignment!;
    await db.customStatement(
      "UPDATE family_sync_identity SET device_lease='new'",
    );
    await db.customStatement(
      "UPDATE typed_family_mirror_executor SET assignment=?",
      [previous + 5],
    );
    c.read(typedFamilyMirrorUiRuntimeProvider)!.requestSync();
    await until(
      () => publisher.scopes.any((scope) => scope.deviceLease == 'new'),
    );
    final latest = publisher.scopes.last;
    expect(latest.executorAssignment, greaterThan(previous + 5));
    expect(await publisher.permitted.first(), isFalse);
    expect(await publisher.permitted.last(), isTrue);
  });

  test(
    'superseded device keeps local edits but its ordinary publisher stops',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement('''
      UPDATE family_sync_identity
      SET enabled=1, owner_uid='first', source_id='source', enabled_revision=1
      WHERE singleton=1
    ''');
      await db.customStatement(
        'INSERT INTO family_mirror_transport_mode(singleton, typed) VALUES (1, 1)',
      );
      final entered = Completer<void>();
      final publisher = _Publisher(
        onFlush: (_) async {
          if (!entered.isCompleted) entered.complete();
        },
      );
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          applicationDeviceModeProvider.overrideWith(
            (_) async => ApplicationDeviceMode.patient,
          ),
          googleAccountProvider.overrideWith(
            (_) => Stream.value(const GoogleAccount(uid: 'first')),
          ),
          typedFamilyMirrorUiPublisherProvider.overrideWithValue(publisher),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        typedFamilyMirrorUiRuntimeProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      await entered.future.timeout(const Duration(seconds: 5));
      final permit = publisher.permitted.first;
      expect(await permit(), isTrue);

      final store = TypedFamilyMirrorStore(db);
      await store.recordConflictState(ownerUid: 'first', state: 'superseded');
      expect(await permit(), isFalse);

      final id = await db
          .into(db.meal)
          .insert(MealCompanion.insert(name: 'Local edit after transfer'));
      final callsBefore = publisher.scopes.length;
      container.read(typedFamilyMirrorUiRuntimeProvider)!.requestSync();
      await container.pump();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(publisher.scopes.length, callsBefore);
      expect(await permit(), isFalse);
      expect(
        (await db
                .customSelect('SELECT name FROM meal WHERE id=$id')
                .getSingle())
            .read<String>('name'),
        'Local edit after transfer',
      );
    },
  );

  test('launch and resume wake immediately while pause stops polling', () {
    fakeAsync((time) {
      final publisher = _Publisher();
      final runtime = _runtime(publisher, (_) async => _firstScope);
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(publisher.scopes, [_firstScope]);

      time.elapse(_interval);
      expect(publisher.scopes, [_firstScope, _firstScope]);

      runtime.setVisibleAccount(null);
      time.elapse(_interval * 2);
      expect(publisher.scopes, [_firstScope, _firstScope]);
      expect(publisher.pauses, 1);

      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      expect(publisher.scopes, [_firstScope, _firstScope, _firstScope]);
      runtime.dispose();
      expect(time.periodicTimerCount, 0);
    });
  });

  test(
    'polling sees a meal committed by a separate SQLite connection',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'typed-mirror-ui',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/db.sqlite');
      final uiDb = DatabaseImpl(NativeDatabase(file));
      addTearDown(uiDb.close);
      await uiDb.customStatement('''
      UPDATE family_sync_identity
      SET enabled=1, owner_uid='first', source_id='source', enabled_revision=1
      WHERE singleton=1
      ''');

      final store = TypedFamilyMirrorStore(uiDb);
      final initialFlush = Completer<void>();
      final mealFound = Completer<TypedFamilyMirrorChange>();
      final publisher = _Publisher(
        onFlush: (scope) async {
          final changes = await store.pending(scope);
          if (!initialFlush.isCompleted) initialFlush.complete();
          if (!mealFound.isCompleted) {
            for (final change in changes.where(
              (change) => change.kind == 'meals',
            )) {
              mealFound.complete(change);
              break;
            }
          }
        },
      );
      final runtime = TypedFamilyMirrorUiRuntime(
        publisher: publisher,
        readScope: (_) async => _firstScope,
        onError: (_, error, stack) {
          if (!mealFound.isCompleted) mealFound.completeError(error, stack);
        },
        pollInterval: const Duration(milliseconds: 20),
      );
      addTearDown(runtime.dispose);
      runtime.setVisibleAccount('first');
      await initialFlush.future.timeout(const Duration(seconds: 5));

      final foregroundDb = sqlite3.open(file.path);
      addTearDown(foregroundDb.dispose);
      foregroundDb.execute('INSERT INTO meal(name) VALUES (?)', [
        'Cross-connection meal',
      ]);
      final id = foregroundDb.lastInsertRowId;
      final change = await mealFound.future.timeout(const Duration(seconds: 5));
      expect(change.id, id.toString());
      expect(change.payload?['name'], 'Cross-connection meal');
    },
  );

  test(
    'cancelling a run fences the old dispatch and allows a later generation',
    () {
      fakeAsync((time) {
        TypedFamilyMirrorScope? scope = _firstScope;
        final inFlight = Completer<void>();
        final publisher = _Publisher(
          onFlush: (value) async {
            if (identical(value, _firstScope)) await inFlight.future;
          },
        );
        final runtime = _runtime(publisher, (_) async => scope);
        runtime.setVisibleAccount('first');
        time.flushMicrotasks();
        final originalPermit = publisher.permitted.single;

        runtime.cancelPendingRun();
        scope = null;
        var canDispatch = true;
        unawaited(originalPermit().then((value) => canDispatch = value));
        time.flushMicrotasks();
        expect(canDispatch, isFalse);
        expect(publisher.pauses, 1);
        runtime.requestSync();
        inFlight.complete();
        time.flushMicrotasks();
        expect(publisher.scopes, [_firstScope]);

        const resumed = TypedFamilyMirrorScope(
          ownerUid: 'first',
          sourceId: 'source',
          consentRevision: 3,
        );
        scope = resumed;
        time.elapse(_interval);
        expect(publisher.scopes, [_firstScope, resumed]);
        runtime.dispose();
      });
    },
  );

  test('account switch invalidates a dispatch and serializes new work', () {
    fakeAsync((time) {
      final firstFlush = Completer<void>();
      final publisher = _Publisher(
        onFlush: (scope) async {
          if (scope == _firstScope) await firstFlush.future;
        },
      );
      final runtime = _runtime(publisher, (uid) async {
        return uid == 'first' ? _firstScope : _secondScope;
      });
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      final firstPermit = publisher.permitted.single;
      unawaited(firstPermit().then((allowed) => expect(allowed, isTrue)));
      time.flushMicrotasks();

      runtime.setVisibleAccount('second');
      unawaited(firstPermit().then((allowed) => expect(allowed, isFalse)));
      time.flushMicrotasks();
      expect(publisher.scopes, [_firstScope]);
      expect(publisher.pauses, 1);

      firstFlush.complete();
      time.flushMicrotasks();
      expect(publisher.scopes, [_firstScope, _secondScope]);
      runtime.dispose();
    });
  });

  test('permission rechecks durable consent and fails closed on pause', () {
    fakeAsync((time) {
      TypedFamilyMirrorScope? scope = _firstScope;
      Completer<TypedFamilyMirrorScope?>? pendingRead;
      final publisher = _Publisher();
      final runtime = _runtime(publisher, (_) async {
        final pending = pendingRead;
        return pending != null ? await pending.future : scope;
      });
      runtime.setVisibleAccount('first');
      time.flushMicrotasks();
      final permit = publisher.permitted.single;

      scope = null;
      unawaited(permit().then((allowed) => expect(allowed, isFalse)));
      time.flushMicrotasks();

      scope = _firstScope;
      final permissionRead = pendingRead = Completer<TypedFamilyMirrorScope?>();
      unawaited(permit().then((allowed) => expect(allowed, isFalse)));
      runtime.setVisibleAccount(null);
      permissionRead.complete(_firstScope);
      time.flushMicrotasks();
      runtime.dispose();
    });
  });
}

TypedFamilyMirrorUiRuntime _runtime(
  _Publisher publisher,
  Future<TypedFamilyMirrorScope?> Function(String) readScope,
) => TypedFamilyMirrorUiRuntime(
  publisher: publisher,
  readScope: readScope,
  onError: (_, error, _) => throw error,
  pollInterval: _interval,
);

final class _Publisher implements TypedFamilyMirrorUiPublisher {
  _Publisher({this.onFlush});

  final Future<void> Function(TypedFamilyMirrorScope)? onFlush;
  final scopes = <TypedFamilyMirrorScope>[];
  final permitted = <Future<bool> Function()>[];
  int pauses = 0;

  @override
  Future<void> flush(
    TypedFamilyMirrorScope scope, {
    required Future<bool> Function() permitted,
  }) async {
    scopes.add(scope);
    this.permitted.add(permitted);
    await onFlush?.call(scope);
  }

  @override
  void pause() => pauses++;
}

class _WatchRemote extends FirestoreRemoteDatabase {
  _WatchRemote(FirebaseFirestore firestore) : super(firestore, 'test');
  int calls = 0;
  ReconcileGrantOutcome outcome = const ReconcileGrantOutcome.reconciled(
    'family',
  );

  @override
  bool get canPublish => true;

  @override
  Future<ReconcileGrantOutcome> reconcileGrantOutcome({
    required TypedFamilyMirrorScope scope,
    required bool enabled,
    required Future<bool> Function() permitted,
  }) async {
    if (!await permitted()) return const ReconcileGrantOutcome.unavailable();
    calls++;
    return outcome;
  }
}

class _WatchFirestore extends Fake implements FirebaseFirestore {
  final _docs = <String, _WatchDocument>{};
  _WatchDocument _document(String path) =>
      _docs.putIfAbsent(path, () => _WatchDocument(path));
  @override
  DocumentReference<Map<String, dynamic>> doc(String documentPath) =>
      _document(documentPath);
  bool listening(String path) => _document(path).controller.hasListener;
  int subscriptions(String path) => _document(path).subscriptions;
  void emit(String path, Map<String, dynamic> data) =>
      _document(path).controller.add(_WatchSnapshot(data));
  void fail(String path) =>
      _document(path).controller.addError(StateError('offline'));
  Future<void> close() async {
    for (final doc in _docs.values) {
      await doc.controller.close();
    }
  }
}

class _WatchDocumentCounts {
  int subscriptions = 0;
  int snapshotCalls = 0;
}

// ignore: subtype_of_sealed_class
class _WatchDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _WatchDocument(this.path);
  @override
  final String path;
  final _counts = _WatchDocumentCounts();
  int get subscriptions => _counts.subscriptions;
  int get snapshotCalls => _counts.snapshotCalls;
  late final controller =
      StreamController<DocumentSnapshot<Map<String, dynamic>>>.broadcast(
        onListen: () => _counts.subscriptions++,
      );
  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    _counts.snapshotCalls++;
    return controller.stream;
  }
}

// ignore: subtype_of_sealed_class
class _WatchSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  _WatchSnapshot(this.value);
  final Map<String, dynamic> value;
  @override
  Map<String, dynamic> data() => value;
  @override
  SnapshotMetadata get metadata => _WatchMetadata();
}

class _WatchMetadata extends Fake implements SnapshotMetadata {
  @override
  bool get isFromCache => false;
  @override
  bool get hasPendingWrites => false;
}
