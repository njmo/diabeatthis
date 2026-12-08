import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family_sync/remote_database_provider.dart';
import '../../../common/l10n/application_language_storage_keys.dart';
import '../../../common/location/residence_country_provider.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data_sources/config/data_source_config.dart';
import '../../../core/data_sources/config/data_source_config_provider.dart';
import '../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import '../../../core/data_sources/firestore/family_membership_path.dart';
import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../data/account_cloud_settings.dart';
import '../data/account_cloud_settings_repository.dart';
import '../data/account_cloud_sync_settings.dart';

const applicationThemeModeKey = 'application-theme-mode';

typedef AccountPreferenceChange =
    AccountCloudSettings Function(AccountCloudSettings);
typedef PersistAccountPreference = Future<void> Function(SharedPreferences);

final syncAccountCloudSettingsProvider = Provider<SyncAccountCloudSettings>(
  SyncAccountCloudSettings.new,
);

/// Best-effort publication of explicit local changes after completed setup.
/// Never runs on provider initialization or while loading settings.
class SyncAccountCloudSettings {
  SyncAccountCloudSettings(this._ref);
  final Ref _ref;
  Future<void> _pending = Future.value();

  /// Capture the account before the asynchronous local write. The returned
  /// operation must only be invoked if local persistence has succeeded.
  PersistAccountPreference? prepare(AccountPreferenceChange change) {
    try {
      final uid = _ref.read(currentFirebaseUidProvider)();
      if (uid == null || uid.isEmpty) return null;
      final remote = _ref.read(
        remoteDatabaseProvider(_ref.read(remoteDatabaseConfigProvider)),
      );
      if (remote == null || remote.currentUid() != uid) return null;
      return (prefs) async {
        try {
          if (!hasInitialConfiguration(prefs) ||
              (isCaregiverOnlyPlatform && !hasSavedCaregiverMode(prefs))) {
            return;
          }
          final country = prefs.getString(residenceCountryKey);
          final defaults = AccountCloudSettings(
            language: AccountCloudLanguage.values.firstWhere(
              (value) =>
                  value.name == prefs.getString(applicationLanguageCodeKey),
              orElse: () => AccountCloudLanguage.system,
            ),
            theme: AccountCloudTheme.values.firstWhere(
              (value) => value.name == prefs.getString(applicationThemeModeKey),
              orElse: () => AccountCloudTheme.system,
            ),
            residenceCountry:
                AccountCloudSettings.isValidResidenceCountry(country)
                ? country
                : null,
          );
          // Serialize this device's explicit writes; never queue offline Firestore
          // writes. A network/authorization failure must not undo local settings.
          _pending = _pending.then((_) async {
            try {
              _requireAccount(remote, uid);
              await AccountCloudSettingsRepository(
                remote.firestore,
                remote.currentUid,
              ).updatePreference(
                uid: uid,
                defaults: defaults,
                change: change,
                authorize: (transaction) =>
                    _authorize(transaction, remote, uid),
              );
            } catch (_) {
              // Optional cloud persistence only.
            }
          });
          await _pending;
        } catch (_) {
          // A missing or unreadable preference never breaks local settings.
        }
      };
    } catch (_) {
      return null;
    }
  }

  /// Capture the signed-in account before an explicit local settings change.
  /// The URL and sources are independent patches; a token is never passed here.
  PersistAccountPreference? prepareSynchronization({
    bool updateUrl = false,
    String? url,
    DataSourceConfig? config,
  }) {
    try {
      final uid = _ref.read(currentFirebaseUidProvider)();
      if (uid == null || uid.isEmpty) return null;
      final remote = _ref.read(
        remoteDatabaseProvider(_ref.read(remoteDatabaseConfigProvider)),
      );
      if (remote == null || remote.currentUid() != uid) return null;
      return (prefs) async {
        if (!hasInitialConfiguration(prefs) ||
            (isCaregiverOnlyPlatform && !hasSavedCaregiverMode(prefs)))
          return;
        final defaults = AccountCloudSyncSettings(
          nightscoutUrl: AccountCloudSyncSettings.portableUrl(
            prefs.getString(nightscoutUrlKey),
          ),
          config: DataSourceConfig(
            bgSource: BgSource.fromStorage(
              prefs.getString(dataSourceBgSourceKey),
            ),
            treatmentsSource: TreatmentsSource.fromStorage(
              prefs.getString(dataSourceTreatmentsSourceKey),
            ),
            pumpStatusSource: PumpStatusSource.fromStorage(
              prefs.getString(dataSourcePumpStatusSourceKey),
            ),
            historySource: HistorySource.fromStorage(
              prefs.getString(dataSourceHistorySourceKey),
            ),
            mirrorToLocal: prefs.getBool(dataSourceMirrorToLocalKey) ?? false,
          ),
        );
        _pending = _pending.then((_) async {
          try {
            await _writeSynchronization(
              remote,
              uid,
              defaults,
              (existing) => AccountCloudSyncSettings(
                nightscoutUrl: updateUrl
                    ? AccountCloudSyncSettings.portableUrl(url)
                    : existing.nightscoutUrl,
                config: config ?? existing.config,
              ),
            );
          } catch (_) {
            // Local preferences remain authoritative until the next explicit save.
          }
        });
        await _pending;
      };
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSetupSynchronization({
    required String uid,
    required AccountCloudSyncSettings settings,
  }) async {
    final remote = _ref.read(
      remoteDatabaseProvider(_ref.read(remoteDatabaseConfigProvider)),
    );
    if (remote == null) throw StateError('Cloud account unavailable');
    await _writeSynchronization(remote, uid, settings, (_) => settings);
  }

  Future<void> _writeSynchronization(
    FirestoreRemoteDatabase remote,
    String uid,
    AccountCloudSyncSettings defaults,
    AccountCloudSyncSettings Function(AccountCloudSyncSettings) change,
  ) async {
    _requireAccount(remote, uid);
    await AccountCloudSettingsRepository(
      remote.firestore,
      remote.currentUid,
    ).updateSynchronization(
      uid: uid,
      defaults: defaults,
      change: change,
      authorize: (transaction) => _authorize(transaction, remote, uid),
    );
  }

  /// Final setup uses the same transaction-scoped admission as live changes.
  Future<void> saveSetup({
    required String uid,
    required AccountCloudSettings settings,
  }) async {
    final remote = _ref.read(
      remoteDatabaseProvider(_ref.read(remoteDatabaseConfigProvider)),
    );
    if (remote == null) throw StateError('Cloud account unavailable');
    _requireAccount(remote, uid);
    await AccountCloudSettingsRepository(
      remote.firestore,
      remote.currentUid,
    ).write(
      uid: uid,
      settings: settings,
      authorize: (transaction) => _authorize(transaction, remote, uid),
    );
  }

  void _requireAccount(FirestoreRemoteDatabase remote, String uid) {
    if (!_ref.mounted ||
        remote.currentUid() != uid ||
        _ref.read(currentFirebaseUidProvider)() != uid) {
      throw StateError('Active account changed');
    }
  }

  Future<Map<String, dynamic>?> _read(
    Transaction transaction,
    DocumentReference<Map<String, dynamic>> reference,
  ) async {
    final doc = await transaction.get(reference);
    if (doc.metadata.isFromCache || doc.metadata.hasPendingWrites) {
      throw StateError('Family scope is not confirmed');
    }
    return doc.data();
  }

  Future<void> _authorize(
    Transaction transaction,
    FirestoreRemoteDatabase remote,
    String uid,
  ) async {
    _requireAccount(remote, uid);
    final firestore = remote.firestore;
    final membership = await _read(
      transaction,
      firestore.doc(familyMembershipPath(uid)),
    );
    if (membership == null ||
        membership['role'] == 'caregiver' ||
        membership['role'] == 'managingCaregiver')
      return;
    final familyId = membership['familyId'];
    if (membership['role'] != 'child' ||
        familyId is! String ||
        familyId.isEmpty ||
        familyId.contains('/')) {
      throw StateError('Family membership is invalid');
    }
    final source = await _read(
      transaction,
      familyMirrorSource(firestore, familyId),
    );
    if (source == null) return;
    final sourceId = source['sourceId'];
    if (source['ownerUid'] != uid ||
        sourceId is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(sourceId)) {
      throw StateError('Family source is invalid');
    }
    final grant = await _read(
      transaction,
      familyPublicationGrant(firestore, familyId, sourceId),
    );
    _requireAccount(remote, uid);
    final db = _ref.read(databaseProvider);
    final store = TypedFamilyMirrorStore(db);
    final (localScope, conflict) = await db.transaction(
      () async => (
        await store.readScope(uid, includeDisabled: true),
        await store.readConflictState(uid),
      ),
    );
    _requireAccount(remote, uid);
    if (conflict.state != null ||
        localScope == null ||
        localScope.sourceId != sourceId ||
        localScope.familyId != familyId ||
        grant == null ||
        grant['sourceId'] != sourceId ||
        grant['consentRevision'] != localScope.consentRevision ||
        grant['publisherEpoch'] != remote.publisherEpoch ||
        (grant.containsKey('deviceLease') &&
            (localScope.deviceLease == null ||
                localScope.deviceLease!.isEmpty ||
                grant['deviceLease'] != localScope.deviceLease)) ||
        (grant['phase'] != null && grant['phase'] != 'active')) {
      throw StateError('This device does not own the confirmed family scope');
    }
  }
}
