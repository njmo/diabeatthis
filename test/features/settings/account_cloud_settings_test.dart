import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/core/data/provider/initial_configuration_provider.dart';
import 'package:diabeatthis/features/settings/application/sync_account_cloud_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/native.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:diabeatthis/features/settings/data/account_cloud_settings.dart';
import 'package:diabeatthis/features/settings/data/account_cloud_settings_repository.dart';
import 'package:diabeatthis/features/settings/data/account_cloud_sync_settings.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:flutter_test/flutter_test.dart';

const _uid = 'synthetic-owner';
const _payload = <String, dynamic>{
  'schemaVersion': 1,
  'language': 'pl',
  'theme': 'dark',
  'residenceCountry': 'PL',
};

class _FirestoreFake implements FirebaseFirestore {
  final document = _DocumentFake();
  final documents = <String, _DocumentFake>{};
  String? requestedPath;
  bool failTransaction = false;
  bool transactionStarted = false;
  Map<String, dynamic>? committedData;
  void Function()? beforeCommit;

  @override
  DocumentReference<Map<String, dynamic>> doc(String documentPath) {
    requestedPath = documentPath;
    return documents[documentPath] ?? document;
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    transactionStarted = true;
    final transaction = _TransactionFake();
    final result = await transactionHandler(transaction);
    if (failTransaction) throw StateError('Synthetic offline transaction');
    beforeCommit?.call();
    committedData = transaction.data;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Test-only SDK stand-in; no live Firebase instance is initialized.
// ignore: subtype_of_sealed_class, must_be_immutable
class _DocumentFake implements DocumentReference<Map<String, dynamic>> {
  _SnapshotFake snapshot = _SnapshotFake(_payload);
  GetOptions? options;
  void Function()? onRead;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    this.options = options;
    onRead?.call();
    return snapshot;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ignore: subtype_of_sealed_class
class _SnapshotFake implements DocumentSnapshot<Map<String, dynamic>> {
  _SnapshotFake(this._data, {bool cached = false, bool pending = false})
    : metadata = _MetadataFake(cached, pending);

  final Map<String, dynamic>? _data;

  @override
  final SnapshotMetadata metadata;

  @override
  bool get exists => _data != null;

  @override
  Map<String, dynamic>? data() => _data;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MetadataFake implements SnapshotMetadata {
  _MetadataFake(this.isFromCache, this.hasPendingWrites);

  @override
  final bool isFromCache;
  @override
  final bool hasPendingWrites;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TransactionFake implements Transaction {
  Map<String, dynamic>? data;

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) => documentReference.get();

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    expect(options, isNull, reason: 'Replace exactly; never merge extra keys');
    this.data = data as Map<String, dynamic>;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RemoteFake extends FirestoreRemoteDatabase {
  _RemoteFake(super.firestore, super.publisherEpoch, this.uid);
  final String? Function() uid;
  @override
  String? currentUid() => uid();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'portable synchronization discards credentials and validates schema',
    () {
      const settings = AccountCloudSyncSettings(
        nightscoutUrl: 'https://nightscout.example.test/',
        config: DataSourceConfig.defaults(),
      );
      final map = settings.toFirestore();
      expect(map['nightscoutUrl'], 'https://nightscout.example.test');
      expect(map.keys, isNot(contains('nightscoutToken')));
      expect(
        AccountCloudSyncSettings.fromFirestore(map).config,
        settings.config,
      );
      for (final invalid in [
        'http://local.example.test',
        'https://user@example.test',
        'https://example.test/?token=synthetic',
        'https://example.test/path',
        'https://example.test/#secret',
      ]) {
        expect(AccountCloudSyncSettings.portableUrl(invalid), isNull);
      }
      expect(
        () => AccountCloudSyncSettings.fromFirestore({
          ...map,
          'nightscoutToken': 'synthetic',
        }),
        throwsFormatException,
      );
    },
  );
  test('synchronization document preserves independent changes', () async {
    final fake = _FirestoreFake();
    final repo = AccountCloudSettingsRepository(fake, () => _uid);
    const initial = AccountCloudSyncSettings(
      nightscoutUrl: 'https://old.example.test',
      config: DataSourceConfig.defaults(),
    );
    fake.document.snapshot = _SnapshotFake(initial.toFirestore());
    expect(
      (await repo.readSynchronization(uid: _uid))?.nightscoutUrl,
      initial.nightscoutUrl,
    );
    expect(fake.requestedPath, 'users/$_uid/settings/synchronization');
    await repo.updateSynchronization(
      uid: _uid,
      defaults: initial,
      change: (existing) => AccountCloudSyncSettings(
        nightscoutUrl: 'https://new.example.test',
        config: existing.config,
      ),
      authorize: (_) async {},
    );
    expect(fake.committedData?['nightscoutUrl'], 'https://new.example.test');
    expect(fake.committedData?['historySource'], 'cloud');
  });

  group('explicit app preference publication', () {
    late _FirestoreFake firestore;
    late ProviderContainer container;
    late SharedPreferences prefs;
    late DatabaseImpl db;
    String? uid;
    const config = (
      backend: RemoteDatabaseBackend.firestore,
      publisherEpoch: 'synthetic',
    );
    AccountCloudSettings change(AccountCloudSettings existing) =>
        AccountCloudSettings(
          language: AccountCloudLanguage.en,
          theme: existing.theme,
          residenceCountry: existing.residenceCountry,
        );
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      uid = _uid;
      firestore = _FirestoreFake();
      db = DatabaseImpl(NativeDatabase.memory());
      firestore.documents['users/$_uid/family/current'] = _DocumentFake()
        ..snapshot = _SnapshotFake(null);
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          currentFirebaseUidProvider.overrideWithValue(() => uid),
          remoteDatabaseConfigProvider.overrideWithValue(config),
          remoteDatabaseProvider(config).overrideWithValue(
            _RemoteFake(firestore, config.publisherEpoch, () => uid),
          ),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });
    test(
      'explicit synchronization save initializes without a token and fences account changes',
      () async {
        await prefs.setBool(initialConfigurationDoneKey, true);
        await prefs.setString('nightscout_token', 'local-secret');
        await prefs.setString(
          'nightscout_url',
          'https://nightscout.example.test',
        );
        final path = 'users/$_uid/settings/synchronization';
        firestore.documents[path] = _DocumentFake()
          ..snapshot = _SnapshotFake(null);
        final sync = container.read(syncAccountCloudSettingsProvider);
        final save = sync.prepareSynchronization()!;
        uid = 'other-account';
        await save(prefs);
        expect(firestore.transactionStarted, isFalse);
        uid = _uid;
        await sync.prepareSynchronization()!(prefs);
        expect(
          firestore.committedData?['nightscoutUrl'],
          'https://nightscout.example.test',
        );
        expect(
          firestore.committedData?.values,
          isNot(contains('local-secret')),
        );
        expect(
          firestore.committedData?.containsKey('nightscoutToken'),
          isFalse,
        );
        firestore.documents[path]!.snapshot = _SnapshotFake(
          firestore.committedData,
        );
        await sync.prepareSynchronization(
          config: const DataSourceConfig.defaults().copyWith(
            historySource: HistorySource.local,
          ),
        )!(prefs);
        expect(
          firestore.committedData?['nightscoutUrl'],
          'https://nightscout.example.test',
        );
        expect(firestore.committedData?['historySource'], 'local');
      },
    );
    test('no write at init or before local setup completion', () async {
      final sync = container.read(syncAccountCloudSettingsProvider);
      expect(firestore.transactionStarted, isFalse);
      await sync.prepare(change)!(prefs);
      expect(firestore.transactionStarted, isFalse);
    });
    test(
      'setup writes for new account and caregiver before local configuration',
      () async {
        final sync = container.read(syncAccountCloudSettingsProvider);
        final settings = AccountCloudSettings.fromFirestore(_payload);
        await sync.saveSetup(uid: _uid, settings: settings);
        expect(firestore.committedData, _payload);
        firestore.committedData = null;
        firestore.documents['users/$_uid/family/current']!.snapshot =
            _SnapshotFake({
              'role': 'caregiver',
              'familyId': 'synthetic-family',
            });
        await sync.saveSetup(uid: _uid, settings: settings);
        expect(firestore.committedData, _payload);
      },
    );
    test('preserves other cloud settings and skips changed account', () async {
      await prefs.setBool(initialConfigurationDoneKey, true);
      final sync = container.read(syncAccountCloudSettingsProvider);
      final save = sync.prepare(change)!;
      uid = 'other-account';
      await save(prefs);
      expect(firestore.transactionStarted, isFalse);
      uid = _uid;
      await sync.prepare(change)!(prefs);
      expect(firestore.committedData, {..._payload, 'language': 'en'});
    });
    test(
      'child preference publication requires matching confirmed active lease',
      () async {
        await prefs.setBool(initialConfigurationDoneKey, true);
        const sourceId = '0123456789abcdef0123456789abcdef';
        const familyId = 'synthetic-family';
        const deviceLease = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        firestore.documents['users/$_uid/family/current']!.snapshot =
            _SnapshotFake({'role': 'child', 'familyId': familyId});
        firestore.documents['families/$familyId/mirror/source'] =
            _DocumentFake()
              ..snapshot = _SnapshotFake({
                'sourceId': sourceId,
                'ownerUid': _uid,
              });
        final grant = _DocumentFake();
        firestore
                .documents['families/$familyId/typedMirrorControls/$sourceId'] =
            grant;
        final activeGrant = <String, dynamic>{
          'sourceId': sourceId,
          'publisherEpoch': config.publisherEpoch,
          'consentRevision': 1,
          'deviceLease': deviceLease,
          'enabled': true,
        };
        grant.snapshot = _SnapshotFake(activeGrant);
        final sync = container.read(syncAccountCloudSettingsProvider);
        final setupSettings = AccountCloudSettings.fromFirestore(_payload);
        Future<void> setupWrite() =>
            sync.saveSetup(uid: _uid, settings: setupSettings);
        await expectLater(setupWrite(), throwsStateError);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, isNull, reason: 'No local scope');
        await db.customStatement(
          'UPDATE family_sync_identity SET owner_uid=?, source_id=?, device_lease=?, enabled=1, enabled_revision=1 WHERE singleton=1',
          [_uid, sourceId, deviceLease],
        );
        await db.customStatement(
          'INSERT OR REPLACE INTO typed_family_mirror_destination(singleton, family_id) VALUES(1, ?)',
          [familyId],
        );
        grant.snapshot = _SnapshotFake({
          ...activeGrant,
          'deviceLease': 'retired',
        });
        await expectLater(setupWrite(), throwsStateError);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, isNull);
        grant.snapshot = _SnapshotFake({
          ...activeGrant,
          'phase': 'transferring',
        });
        await expectLater(setupWrite(), throwsStateError);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, isNull);
        grant.snapshot = _SnapshotFake(activeGrant);
        await setupWrite();
        expect(firestore.committedData, _payload);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, {..._payload, 'language': 'en'});
        // Legacy installations without a lease remain compatible, but a
        // current leased grant must still match the local device.
        grant.snapshot = _SnapshotFake({...activeGrant}..remove('deviceLease'));
        await setupWrite();
        expect(firestore.committedData, _payload);
        await db.customStatement(
          'UPDATE family_sync_identity SET device_lease=NULL WHERE singleton=1',
        );
        await setupWrite();
        expect(firestore.committedData, _payload);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, {..._payload, 'language': 'en'});
        grant.snapshot = _SnapshotFake(activeGrant);
        await expectLater(setupWrite(), throwsStateError);
      },
    );
    test(
      'rejects unconfirmed account membership and offline failures',
      () async {
        await prefs.setBool(initialConfigurationDoneKey, true);
        final sync = container.read(syncAccountCloudSettingsProvider);
        firestore.documents['users/$_uid/family/current']!.snapshot =
            _SnapshotFake(null, cached: true);
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, isNull);
        firestore.documents['users/$_uid/family/current']!.snapshot =
            _SnapshotFake(null);
        firestore.failTransaction = true;
        await sync.prepare(change)!(prefs);
        expect(firestore.committedData, isNull);
      },
    );
  });
  group('account cloud settings schema', () {
    test('round trips only the four allowed fields', () {
      final settings = AccountCloudSettings.fromFirestore(_payload);
      expect(settings.language, AccountCloudLanguage.pl);
      expect(settings.theme, AccountCloudTheme.dark);
      expect(settings.residenceCountry, 'PL');
      expect(settings.toFirestore(), _payload);
    });

    test('all enum values and null override round trip', () {
      for (final language in AccountCloudLanguage.values) {
        for (final theme in AccountCloudTheme.values) {
          final settings = AccountCloudSettings(
            language: language,
            theme: theme,
            residenceCountry: null,
          );
          final payload = settings.toFirestore();
          expect(payload.containsKey('residenceCountry'), isTrue);
          expect(
            AccountCloudSettings.fromFirestore(payload).toFirestore(),
            payload,
          );
        }
      }
    });

    test('rejects absent, unexpected, wrong-version and invalid fields', () {
      for (final key in _payload.keys) {
        expect(
          () => AccountCloudSettings.fromFirestore({..._payload}..remove(key)),
          throwsFormatException,
        );
      }
      for (final change in <Map<String, dynamic>>[
        {'syntheticDeviceSetting': 'local-only'},
        {'schemaVersion': 2},
        {'schemaVersion': 1.0},
        {'schemaVersion': '1'},
        {'language': 'fr'},
        {'language': null},
        {'theme': 'automatic'},
        {'theme': false},
        {'residenceCountry': 'pl'},
        {'residenceCountry': 'Poland'},
        {'residenceCountry': 'PL\n'},
        {'residenceCountry': '123'},
        {'residenceCountry': 12},
      ]) {
        expect(
          () => AccountCloudSettings.fromFirestore({..._payload, ...change}),
          throwsFormatException,
        );
      }
      expect(
        () => AccountCloudSettings(
          language: AccountCloudLanguage.system,
          theme: AccountCloudTheme.system,
          residenceCountry: 'Poland',
        ),
        throwsArgumentError,
      );
    });
  });

  group('account cloud settings SDK repository', () {
    late _FirestoreFake firestore;
    late AccountCloudSettingsRepository repository;
    String? uid;
    final settings = AccountCloudSettings.fromFirestore(_payload);

    setUp(() {
      uid = _uid;
      firestore = _FirestoreFake();
      repository = AccountCloudSettingsRepository(firestore, () => uid);
    });

    test('reads only from server and uses the account settings path', () async {
      expect((await repository.read(uid: _uid))?.toFirestore(), _payload);
      expect(firestore.requestedPath, 'users/$_uid/settings/current');
      expect(firestore.document.options?.source, Source.server);
    });

    test('confirmed nonexistent document is null, not defaults', () async {
      firestore.document.snapshot = _SnapshotFake(null);
      expect(await repository.read(uid: _uid), isNull);
    });

    test(
      'rejects cache and pending writes even for an absent document',
      () async {
        for (final data in [_payload, null]) {
          for (final snapshot in [
            _SnapshotFake(data, cached: true),
            _SnapshotFake(data, pending: true),
          ]) {
            firestore.document.snapshot = snapshot;
            await expectLater(repository.read(uid: _uid), throwsStateError);
            await expectLater(
              repository.write(
                uid: _uid,
                settings: settings,
                authorize: (_) async {},
              ),
              throwsStateError,
            );
            expect(firestore.committedData, isNull);
          }
        }
      },
    );

    test(
      'rejects signed out or a different account before accessing SDK',
      () async {
        for (final active in [null, 'other-synthetic-account']) {
          uid = active;
          await expectLater(repository.read(uid: _uid), throwsStateError);
          await expectLater(
            repository.write(
              uid: _uid,
              settings: settings,
              authorize: (_) async {},
            ),
            throwsStateError,
          );
        }
        expect(firestore.requestedPath, isNull);
        expect(firestore.transactionStarted, isFalse);
      },
    );

    test(
      'account change during read or transactional read rejects result',
      () async {
        firestore.document.onRead = () => uid = 'other-synthetic-account';
        await expectLater(repository.read(uid: _uid), throwsStateError);
        uid = _uid;
        await expectLater(
          repository.write(
            uid: _uid,
            settings: settings,
            authorize: (_) async {},
          ),
          throwsStateError,
        );
        expect(firestore.committedData, isNull);
      },
    );

    test('write replaces exact fields in an online transaction', () async {
      for (final data in [_payload, null]) {
        firestore.document.snapshot = _SnapshotFake(data);
        await repository.write(
          uid: _uid,
          settings: settings,
          authorize: (_) async {},
        );
        expect(firestore.requestedPath, 'users/$_uid/settings/current');
        expect(firestore.transactionStarted, isTrue);
        expect(firestore.committedData, _payload);
      }
    });

    test(
      'does not overwrite unknown schema or fallback on failed commit',
      () async {
        firestore.document.snapshot = _SnapshotFake({
          ..._payload,
          'schemaVersion': 2,
        });
        await expectLater(repository.read(uid: _uid), throwsFormatException);
        await expectLater(
          repository.write(
            uid: _uid,
            settings: settings,
            authorize: (_) async {},
          ),
          throwsFormatException,
        );
        expect(firestore.committedData, isNull);
        firestore.document.snapshot = _SnapshotFake(_payload);
        firestore.failTransaction = true;
        await expectLater(
          repository.write(
            uid: _uid,
            settings: settings,
            authorize: (_) async {},
          ),
          throwsStateError,
        );
        expect(firestore.committedData, isNull);
      },
    );

    test('account change during commit never reports success', () async {
      firestore.beforeCommit = () => uid = 'other-synthetic-account';
      await expectLater(
        repository.write(
          uid: _uid,
          settings: settings,
          authorize: (_) async {},
        ),
        throwsStateError,
      );
    });
  });
}
