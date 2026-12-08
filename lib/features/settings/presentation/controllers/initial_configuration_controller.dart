import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../common/family_sync/enable_initial_family_sharing.dart';
import '../../../../common/l10n/application_language.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/l10n/resolve_application_locale.dart';
import '../../../../common/meal_advisor/meal_decision_preferences.dart';
import '../../../../common/meal_advisor/meal_decision_preferences_provider.dart';
import '../../../../common/notifier_provider/simple_provider.dart';
import '../../../../common/platform/external_app_installation_checker.dart';
import '../../../../core/data/provider/initial_configuration_provider.dart';
import '../../../../core/data/provider/shared_prefs_provider.dart';
import '../../../../core/data_sources/config/data_source_config.dart';
import '../../../../core/data_sources/config/data_source_config_provider.dart';
import '../../../../core/data_sources/config/data_source_option_availability.dart';
import '../../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import '../../../../core/data_sources/nightscout/providers/nightscout_url_provider.dart';
import '../../../../core/logger/logger.dart';
import '../../../../foreground/service/monitoring_startup_exception.dart';
import '../../application/apply_caregiver_configuration_use_case.dart';
import '../../application/apply_initial_configuration_use_case.dart';
import '../../application/apply_initial_family_configuration_provider.dart';
import '../../data/models/initial_configuration_state.dart';

part 'initial_configuration_controller.g.dart';

@riverpod
class InitialConfigurationController extends _$InitialConfigurationController
    with Logging {
  late ApplyInitialConfigurationUseCase _applyInitialConfigurationUseCase;

  @override
  Future<InitialConfigurationState> build() async {
    _applyInitialConfigurationUseCase = ref.watch(
      applyInitialConfigurationUseCaseProvider,
    );
    final config = await ref.read(dataSourceConfigProvider.future);
    final language = await ref.read(
      applicationLanguageControllerProvider.future,
    );
    final nightscoutUrl = await ref.read(nightscoutUrlProvider.future);
    final nightscoutToken = await ref.read(nightscoutTokenProvider.future);
    final userName = await ref.read(nameProvider.future);
    final prefs = await ref.read(sharedPrefsProvider.future);

    return InitialConfigurationState(
      config: config,
      language: language,
      nightscoutUrl: nightscoutUrl,
      nightscoutToken: nightscoutToken,
      userName: userName,
      tempTargetsEnabled:
          prefs.getBool(nightscoutTempTargetsEnabledKey) == true &&
          nightscoutToken.trim().isNotEmpty,
      lowTreatmentsEnabled:
          prefs.getBool(nightscoutLowTreatmentsEnabledKey) == true &&
          nightscoutToken.trim().isNotEmpty,
    );
  }

  InitialConfigurationState? get _currentState {
    return state.maybeWhen(data: (value) => value, orElse: () => null);
  }

  void setDataSourceConfig(DataSourceConfig config) {
    _update((previous) {
      if (previous.config == config) return previous;

      return previous.copyWith(config: config, clearSubmitError: true);
    });
  }

  void setUserName(String value) {
    _update((previous) {
      return previous.copyWith(userName: value, clearSubmitError: true);
    });
  }

  void setLanguage(ApplicationLanguage value) {
    _update((previous) {
      return previous.copyWith(language: value, clearSubmitError: true);
    });
  }

  void setNightscoutUrl(String value) {
    _update((previous) {
      return previous.copyWith(nightscoutUrl: value, clearSubmitError: true);
    });
  }

  void setNightscoutToken(String value) {
    _update((previous) {
      return previous.copyWith(nightscoutToken: value, clearSubmitError: true);
    });
  }

  Future<bool> submit({
    InitialConfigurationBinding? chatSetupBinding,
    Future<void> Function()? ensureLocalOwner,
    String? nightscoutUrl,
    String? nightscoutToken,
    bool enableFamilySharing = false,
    bool? tempTargetsEnabled,
    bool? lowTreatmentsEnabled,
    MealDecisionPreferences? mealDecisionPreferences,
  }) async {
    final current = _currentState;
    if (current == null || current.isSaving) return false;

    _setSaving();
    final messages = lookupAppLocalizations(
      resolveApplicationLocale(current.language),
    );

    try {
      await ref.read(
        configureMealDecisionPreferencesProvider,
      )(mealDecisionPreferences, () async {
        final reconcileSharing = ref.read(
          reconcileInitialFamilySharingProvider,
        );
        await ensureLocalOwner?.call();
        await reconcileSharing(enableFamilySharing);
        final apply = enableFamilySharing
            ? ref.read(applyInitialFamilyConfigurationProvider)
            : _applyInitialConfigurationUseCase;
        await apply(
          chatSetupBinding: chatSetupBinding,
          ensureLocalOwner: ensureLocalOwner,
          tempTargetsEnabled: tempTargetsEnabled ?? current.tempTargetsEnabled,
          lowTreatmentsEnabled:
              lowTreatmentsEnabled ?? current.lowTreatmentsEnabled,
          config: current.config,
          nightscoutUrl: (nightscoutUrl ?? current.nightscoutUrl).trim(),
          nightscoutToken: (nightscoutToken ?? current.nightscoutToken).trim(),
          childName: current.userName.trim(),
          language: current.language,
        );
      });
      // Completion is already committed. Retryable consent-marker cleanup must
      // not roll back a completed configuration or its advisor preference.
      try {
        await ref.read(reconcileInitialFamilySharingProvider)(true);
      } catch (error) {
        logW('Completed setup consent cleanup deferred (${error.runtimeType})');
      }
      return true;
    } on DataSourceConfigUnavailableException catch (e, st) {
      logE(
        'Initial configuration source unavailable',
        error: e,
        stackTrace: st,
      );
      _setSubmitError(_unavailableSourceMessage(e, messages));
      return false;
    } catch (e, st) {
      logE('Initial configuration failed', error: e, stackTrace: st);
      _setSubmitError(
        e is FamilySharingSetupFailure
            ? messages.familyOperationFailed
            : e is MonitoringStartupException
            ? messages.settingsMonitoringStartFailed
            : current.config.usesCloud
            ? messages.settingsConnectionError
            : messages.settingsInitialSaveError,
      );
      return false;
    }
  }

  Future<bool> submitCaregiver({
    InitialConfigurationBinding? chatSetupBinding,
    required String url,
    required String token,
    MealDecisionPreferences? mealDecisionPreferences,
  }) async {
    final current = _currentState;
    if (current == null || current.isSaving) return false;
    _setSaving();
    try {
      await ref.read(configureMealDecisionPreferencesProvider)(
        mealDecisionPreferences,
        () async {
          await ref.read(applyCaregiverConfigurationProvider)(
            chatSetupBinding: chatSetupBinding,
            url: url,
            token: token,
            userName: current.userName,
            language: current.language,
          );
        },
      );
      return true;
    } catch (error) {
      logW('Caregiver setup failed (${error.runtimeType})');
      _setSubmitError(
        lookupAppLocalizations(
          resolveApplicationLocale(current.language),
        ).settingsCaregiverSaveFailed,
      );
      return false;
    }
  }

  String _unavailableSourceMessage(
    DataSourceConfigUnavailableException error,
    AppLocalizations messages,
  ) {
    final appNames = error.missingApps.map(_externalDataAppName).join(', ');
    return messages.settingsMissingAppsSaveError(appNames);
  }

  String _externalDataAppName(ExternalDataApp app) {
    return switch (app) {
      ExternalDataApp.aaps => 'AAPS',
      ExternalDataApp.xdrip => 'xDrip+',
    };
  }

  void _setSaving() {
    _update((previous) {
      return previous.copyWith(isSaving: true, clearSubmitError: true);
    });
  }

  void _setSubmitError(String message) {
    _update((previous) {
      return previous.copyWith(isSaving: false, submitError: message);
    });
  }

  void _update(
    InitialConfigurationState Function(InitialConfigurationState previous)
    mapper,
  ) {
    final previous = _currentState;
    if (previous == null) return;

    state = AsyncData(mapper(previous));
  }
}
