import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../common/auth/google_authentication_providers.dart';
import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/family_sync/remote_database_provider.dart';
import '../../../../common/family_sync/restore_child_from_cloud_use_case.dart';
import '../../../../common/family_sync/solo_mirror_backup_provider.dart';
import '../../../../common/family_sync/solo_mirror_snapshot.dart';
import '../../../../common/family_sync/reset_child_cloud_mirror_use_case.dart';
import '../../../../common/family/family_management_context.dart';
import '../../../../common/family/family_providers.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/l10n/application_language.dart';
import '../../../../common/location/residence_country_provider.dart';
import '../../../../common/location/residence_country_settings_controller.dart';
import '../../../../common/privacy/data_consent.dart';
import '../../../../common/privacy/data_consent_dialog.dart';
import '../../../../common/theme/application_theme_mode_controller.dart';
import '../../../../common/meal_advisor/meal_decision_preferences.dart';
import '../../../../common/meal_advisor/meal_decision_preferences_provider.dart';
import '../../../../common/setup/domain/setup_feature.dart';
import '../../../../common/setup/domain/setup_feature_option.dart';
import '../../../../common/setup/platform/native_setup_permission_gateway.dart';
import '../../../../core/data/provider/shared_prefs_provider.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../core/data_sources/config/data_source_option_availability.dart';
import '../../../../core/data_sources/config/data_source_config.dart';
import '../../data/account_cloud_sync_settings.dart';
import '../../../../core/notifications/providers/notification_retry_preferences.dart';
import '../../../family_chat/data/family_chat_preferences_provider.dart';
import '../../../family_chat/domain/family_chat_preferences.dart';
import '../../application/validate_setup_nightscout_use_case.dart';
import '../../application/sync_account_cloud_settings.dart';
import '../../data/account_cloud_settings.dart';
import '../../data/account_cloud_settings_repository.dart';
import '../controllers/initial_configuration_controller.dart';
import '../setup/setup_wizard.dart';
import '../setup/setup_cloud_restore.dart';
import '../setup/setup_wizard_state.dart';

final readSetupLocalDataOwnerProvider = Provider<Future<String?> Function()>((
  ref,
) {
  return () async {
    final db = ref.read(databaseProvider);
    final row = await db
        .customSelect(
          'SELECT owner_uid FROM family_sync_identity WHERE singleton=1',
        )
        .getSingle();
    return row.readNullable<String>('owner_uid');
  };
});

final setupLocalDataOwnerProvider = FutureProvider.autoDispose<String?>(
  (ref) => ref.watch(readSetupLocalDataOwnerProvider)(),
);

@RoutePage()
class InitialConfigurationPage extends ConsumerWidget {
  const InitialConfigurationPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(initialConfigurationControllerProvider);
    final availability = ref.watch(dataSourceOptionAvailabilityProvider);
    final retryPreference = ref.watch(notificationRetriesEnabledProvider);
    final localOwner = ref.watch(setupLocalDataOwnerProvider);
    if (localOwner.hasError) {
      return Scaffold(
        body: Center(child: Text(context.lang.setupCloudRestoreFailed)),
      );
    }
    if (localOwner.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (retryPreference.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    FirestoreRemoteDatabase? remote() => ref.read(
      remoteDatabaseProvider(ref.read(remoteDatabaseConfigProvider)),
    );

    Future<String?> readOwner() => ref.read(readSetupLocalDataOwnerProvider)();

    Future<void> ensureLocalOwner(SetupWizardState value) async {
      final owner = await readOwner();
      final uid = ref.read(currentFirebaseUidProvider)();
      if (owner != null &&
          (value.mode != SetupDeviceMode.patient ||
              value.googleAccount?.uid != owner ||
              uid != owner)) {
        throw StateError('Local database belongs to a different account');
      }
    }

    Future<bool> mayFinish(SetupWizardState value) async {
      try {
        await ensureLocalOwner(value);
        if (context.mounted) return true;
      } catch (_) {}
      if (context.mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.setupChooseAccountFirst)),
        );
      return false;
    }

    Future<SetupCloudRestoreOffer?> inspectCloud(String uid) async {
      final owner = await readOwner();
      if (owner != null && owner != uid)
        throw StateError('Local database belongs to a different account');
      final database = remote();
      if (database == null || database.currentUid() != uid) {
        throw StateError('Cloud account unavailable');
      }
      final settings = await AccountCloudSettingsRepository(
        database.firestore,
        database.currentUid,
      ).read(uid: uid);
      AccountCloudSyncSettings? synchronization;
      try {
        synchronization = await AccountCloudSettingsRepository(
          database.firestore,
          database.currentUid,
        ).readSynchronization(uid: uid);
      } catch (_) {
        // Optional additional preferences; older deployed rules or legacy
        // accounts must not prevent restoring the existing mirror.
      }
      final useCase = ref.read(restoreChildFromCloudUseCaseProvider);
      final mirror = isCaregiverOnlyPlatform
          ? null
          : await useCase.restoreIfRemoteSourceExists(
              childUid: uid,
              isCurrentAccount: () async =>
                  context.mounted && database.currentUid() == uid,
            );
      if (!context.mounted || database.currentUid() != uid)
        throw StateError('Cloud account changed');
      final hasMirror = mirror?.sourceId != null;
      final pendingReset = isCaregiverOnlyPlatform
          ? null
          : await ref
                .read(resetChildCloudMirrorUseCaseProvider)
                .pendingRemoteSourceId(uid);
      if (!context.mounted || database.currentUid() != uid)
        throw StateError('Cloud account changed');
      SoloMirrorHead? soloHead;
      if (!isCaregiverOnlyPlatform && !hasMirror && pendingReset == null) {
        try {
          soloHead = await ref.read(soloMirrorBackupProvider)?.probe(uid);
        } catch (_) {
          // No eligible solo source; the family restore path stays independent.
        }
      }
      if (!context.mounted || database.currentUid() != uid)
        throw StateError('Cloud account changed');
      if (!hasMirror &&
          soloHead == null &&
          settings == null &&
          synchronization == null &&
          pendingReset == null)
        return null;
      return SetupCloudRestoreOffer(
        hasMirror: hasMirror || pendingReset != null,
        remoteSourceId: pendingReset ?? mirror?.sourceId,
        resetPending: pendingReset != null,
        settings: settings,
        synchronization: synchronization,
        soloHead: soloHead,
        alreadyInstalled: mirror?.alreadyInstalled == true,
        transferPending: mirror?.transferPending == true,
        intentPending: mirror?.intentPending == true,
        remoteRecordCount: mirror?.remoteRecordCount,
        remoteTransferInProgress: mirror?.remoteTransferInProgress == true,
        sharingEnabled: mirror?.grantEnabled,
        localRecordCount:
            soloHead != null ||
                (hasMirror &&
                    mirror?.alreadyInstalled != true &&
                    (mirror?.transferPending != true ||
                        mirror?.intentPending == true))
            ? await useCase.countLocalUserRecords()
            : 0,
      );
    }

    Future<SetupCloudRestoreResult> resetCloud(
      String uid,
      SetupCloudRestoreOffer offer,
    ) async {
      final database = remote();
      final source = offer.remoteSourceId;
      if (database == null || source == null || database.currentUid() != uid)
        throw StateError('Cloud account changed');
      final result = await ref
          .read(resetChildCloudMirrorUseCaseProvider)
          .reset(
            childUid: uid,
            expectedRemoteSourceId: source,
            confirmed: true,
            isCurrentAccount: () async =>
                context.mounted && database.currentUid() == uid,
          );
      return SetupCloudRestoreResult(
        restoredMirror: true,
        sharingEnabled: result.grantEnabled,
      );
    }

    Future<SetupCloudRestoreResult> restoreCloud(
      String uid,
      SetupCloudRestoreOffer offer,
      bool allowReplace,
    ) async {
      final database = remote();
      if (database == null || database.currentUid() != uid)
        throw StateError('Cloud account changed');
      Future<bool> current() async =>
          context.mounted && database.currentUid() == uid;
      if (offer.blocksRestore) throw StateError('Cloud restore unavailable');
      RestoreChildFromCloudResult? imported;
      if (offer.hasMirror && offer.transferPending) {
        imported = await ref
            .read(restoreChildFromCloudUseCaseProvider)
            .resumePendingTransfer(
              childUid: uid,
              isCurrentAccount: current,
              allowReplaceLocalData: allowReplace,
            );
      } else if (offer.hasMirror && offer.alreadyInstalled) {
        imported = await ref
            .read(restoreChildFromCloudUseCaseProvider)
            .restoreIfRemoteSourceExists(
              childUid: uid,
              isCurrentAccount: current,
            );
        if (!imported.alreadyInstalled)
          throw StateError('Cloud source changed; check again');
      } else if (offer.hasMirror) {
        imported = await ref
            .read(restoreChildFromCloudUseCaseProvider)
            .transferToThisPhone(
              childUid: uid,
              isCurrentAccount: current,
              allowReplaceLocalData: allowReplace,
            );
      }
      if (offer.soloHead != null) {
        final service = ref.read(soloMirrorBackupProvider);
        if (service == null || !await current())
          throw StateError('Private backup unavailable');
        await service.restore(
          uid: uid,
          expectedHead: offer.soloHead!,
          userConfirmed: true,
          allowReplaceLocalData: allowReplace,
        );
      }
      final settings = offer.settings;
      if (settings != null) {
        if (!await current()) throw StateError('Cloud account changed');
        await ref
            .read(applicationLanguageControllerProvider.notifier)
            .setLanguage(
              applicationLanguageByCode(settings.language.name),
              syncToCloud: false,
            );
        if (!await current()) throw StateError('Cloud account changed');
        await ref
            .read(applicationThemeModeControllerProvider.notifier)
            .setMode(
              ThemeMode.values.byName(settings.theme.name),
              syncToCloud: false,
            );
        if (!await current()) throw StateError('Cloud account changed');
        await ref
            .read(residenceCountrySettingsControllerProvider)
            .save(settings.residenceCountry, syncToCloud: false);
      }
      if (!await current()) throw StateError('Cloud account changed');
      return SetupCloudRestoreResult(
        restoredMirror:
            imported?.restored == true || imported?.alreadyInstalled == true,
        restoredSolo: offer.soloHead != null,
        sharingEnabled: imported?.grantEnabled,
      );
    }

    Future<void> saveCloudPreferences(SetupWizardState value) async {
      final uid = value.googleAccount?.uid;
      if (uid == null || value.cloudManualSetup || !context.mounted) return;
      try {
        final database = remote();
        if (database == null || database.currentUid() != uid) return;
        final prefs = await ref.read(sharedPrefsProvider.future);
        final rawCountry = prefs.getString(residenceCountryKey);
        final country = AccountCloudSettings.isValidResidenceCountry(rawCountry)
            ? rawCountry
            : null;
        final theme = AccountCloudTheme.values.firstWhere(
          (mode) => mode.name == prefs.getString(applicationThemeModeKey),
          orElse: () => AccountCloudTheme.system,
        );
        if (!context.mounted || database.currentUid() != uid) return;
        await ref
            .read(syncAccountCloudSettingsProvider)
            .saveSetup(
              uid: uid,
              settings: AccountCloudSettings(
                language: AccountCloudLanguage.values.byName(
                  value.language.code,
                ),
                theme: theme,
                residenceCountry: country,
              ),
            );
        if (!context.mounted || database.currentUid() != uid) return;
        await ref
            .read(syncAccountCloudSettingsProvider)
            .saveSetupSynchronization(
              uid: uid,
              settings: AccountCloudSyncSettings(
                nightscoutUrl: AccountCloudSyncSettings.portableUrl(
                  value.nightscoutUrl,
                ),
                config: value.mode == SetupDeviceMode.caregiver
                    ? const DataSourceConfig.defaults()
                    : value.config,
              ),
            );
      } catch (_) {
        // Saving a cloud preference is optional; never fail completed local setup.
      }
    }

    Future<bool> saveWithRetries(
      SetupWizardState value,
      Future<bool> Function() apply,
    ) async {
      try {
        final saved = await configureNotificationRetries(
          value.notificationRetrySelection,
          apply,
        );
        if (saved && context.mounted) {
          ref.invalidate(notificationRetriesEnabledProvider);
        }
        return saved;
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.lang.notificationRetrySaveError)),
          );
        }
        return false;
      }
    }

    return state.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, _) => Scaffold(
        body: Center(child: Text(context.lang.settingsGenericError(error))),
      ),
      data: (draft) => availability.when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (error, _) => Scaffold(
          body: Center(
            child: Text(
              context.lang.settingsDataSourcesAvailabilityError(error),
            ),
          ),
        ),
        data: (sources) => SetupWizard(
          inspectCloudRestore: inspectCloud,
          readLocalDataOwner: readOwner,
          restoreCloud: restoreCloud,
          resetCloud: resetCloud,
          loadFamilyChatPreferences: (uid) async {
            if (ref.read(sharedPrefsProvider).hasError) {
              ref.invalidate(sharedPrefsProvider);
            }
            final prefs = await ref.read(sharedPrefsProvider.future);
            final saved = prefs.getString(familyChatPreferencesKey(uid));
            return saved == null ? null : FamilyChatPreferences.decode(saved);
          },
          familyRepository: ref.watch(secureFamilyRepositoryProvider),
          familyContext: FamilyManagementContext.initialSetup,
          authentication: ref.read(googleAuthenticationRepositoryProvider),
          permissions: const NativeSetupPermissionGateway(),
          checkNightscoutConnection: ref.read(validateSetupNightscoutProvider),
          availability: sources,
          saving: draft.isSaving,
          saveError: draft.submitError,
          initialState: SetupWizardState(
            initialNotificationRetriesEnabled:
                retryPreference.asData?.value ?? true,
            familyChatPreferences:
                ref.watch(googleAccountProvider).asData?.value == null
                ? const FamilyChatPreferences()
                : ref.watch(familyChatPreferencesProvider).asDraft(),
            mealDecisionPreferences: ref.watch(mealDecisionPreferencesProvider),
            config: draft.config,
            language: draft.language,
            name: draft.userName,
            nightscoutUrl: draft.nightscoutUrl,
            nightscoutToken: draft.nightscoutToken,
            cloudRestoredChildUid: localOwner.asData?.value,
            initialOptions: {
              if (draft.tempTargetsEnabled)
                SetupFeatureOptionId.activityTempTargetUpload,
              if (draft.lowTreatmentsEnabled)
                SetupFeatureOptionId.lowTreatmentCarbohydrateUpload,
            },
          ),
          onSaveCaregiver: (value) async {
            if (!await mayFinish(value)) return false;
            final controller = ref.read(
              initialConfigurationControllerProvider.notifier,
            );
            controller.setUserName(value.name);
            controller.setLanguage(value.language);
            final saved = await saveWithRetries(
              value,
              () => ref.read(configureFamilyChatPreferencesProvider)(
                value.familyChatPreferences,
                (binding) => controller.submitCaregiver(
                  chatSetupBinding: binding,
                  mealDecisionPreferences: value.mealDecisionPreferences
                      .copyWith(
                        method: MealDecisionMethod.app,
                        caregiverResponsesEnabled:
                            value.selected.contains(
                              SetupFeatureId.caregiverMealDecisions,
                            ) &&
                            value
                                .mealDecisionPreferences
                                .caregiverResponsesEnabled,
                      ),
                  url: value.nightscoutUrl,
                  token: value.nightscoutToken,
                ),
                expectedUid: value.googleAccount?.uid,
              ),
            );
            if (saved && context.mounted) {
              await saveCloudPreferences(value);
            }
            if (saved && context.mounted) {
              context.router.replace(NamedRoute('DashboardRoute'));
            }
            return saved;
          },
          onSavePatient: (value) async {
            if (!await mayFinish(value)) return false;
            if (value.shareData) {
              if (!context.mounted) return false;
              // Declining continues the setup without family sharing; it can
              // be turned on later in the family settings.
              if (!await ensureDataConsent(context, DataConsentScope.family)) {
                value.selected.remove(SetupFeatureId.familyChat);
              }
            }
            final controller = ref.read(
              initialConfigurationControllerProvider.notifier,
            );
            controller.setUserName(value.name);
            controller.setLanguage(value.language);
            controller.setDataSourceConfig(value.config);
            final saved = await saveWithRetries(
              value,
              () => ref.read(configureFamilyChatPreferencesProvider)(
                value.shareData ? value.familyChatPreferences : null,
                (binding) => controller.submit(
                  chatSetupBinding: binding,
                  ensureLocalOwner: () => ensureLocalOwner(value),
                  mealDecisionPreferences: value.mealDecisionPreferences,
                  enableFamilySharing: value.shareData,
                  tempTargetsEnabled: value.enabledOptions.contains(
                    SetupFeatureOptionId.activityTempTargetUpload,
                  ),
                  lowTreatmentsEnabled: value.enabledOptions.contains(
                    SetupFeatureOptionId.lowTreatmentCarbohydrateUpload,
                  ),
                  nightscoutUrl: value.nightscoutUrl,
                  nightscoutToken: value.nightscoutToken,
                ),
                expectedUid: value.googleAccount?.uid,
              ),
            );
            if (saved && context.mounted) {
              await saveCloudPreferences(value);
            }
            if (saved && context.mounted) {
              context.router.replace(NamedRoute('DashboardRoute'));
            }
            return saved;
          },
        ),
      ),
    );
  }
}
