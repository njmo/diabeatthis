import 'package:flutter/material.dart';

import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/auth/google_authentication_repository.dart';
import '../../../../common/family/family_management_context.dart';
import '../../../../common/family/family_pairing_repository.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/l10n/application_language.dart';
import '../../../../common/l10n/resolve_application_locale.dart';
import '../../../../common/setup/domain/setup_account_choice.dart';
import '../../../../common/setup/domain/setup_feature.dart';
import '../../../../common/setup/domain/setup_permission_gateway.dart';
import '../../../../common/setup/domain/setup_step.dart';
import '../../../../common/setup/domain/validate_setup_module_use_case.dart';
import '../../../../common/widgets/form_step_header.dart';
import '../../../../common/widgets/show_localized_dialog.dart';
import '../../../../core/data_sources/config/data_source_option_availability.dart';
import '../../../../core/logger/logger.dart';
import '../../../../core/drift/family_sync/import_child_mirror_restore.dart';
import '../../../family_chat/domain/family_chat_preferences.dart';
import 'setup_labels.dart';
import 'setup_cloud_restore.dart';
import 'setup_wizard_controller.dart';
import 'setup_wizard_state.dart';
import 'steps/setup_access_step.dart';
import 'steps/setup_cloud_restore_step.dart';
import 'steps/setup_ai_module.dart';
import 'steps/setup_data_module.dart';
import 'steps/setup_family_module.dart';
import 'steps/setup_feature_options_module.dart';
import 'steps/setup_features_step.dart';
import 'steps/setup_meal_advisor_module.dart';
import 'steps/setup_nightscout_module.dart';
import 'steps/setup_role_step.dart';
import 'steps/setup_start_step.dart';
import 'steps/setup_summary_step.dart';
import 'widgets/setup_language_control.dart';
import 'widgets/setup_step_heading.dart';
import 'widgets/setup_wizard_actions.dart';

class SetupWizard extends StatefulWidget {
  const SetupWizard({
    super.key,
    required this.initialState,
    required this.availability,
    this.onSavePatient,
    this.onSaveCaregiver,
    this.familyRepository,
    this.familyContext = FamilyManagementContext.settings,
    this.saving = false,
    this.saveError,
    this.authentication,
    this.permissions,
    this.checkNightscoutConnection,
    this.loadFamilyChatPreferences,
    this.inspectCloudRestore,
    this.readLocalDataOwner,
    this.restoreCloud,
    this.resetCloud,
  });
  final SetupWizardState initialState;
  final DataSourceOptionAvailability availability;
  final Future<bool> Function(SetupWizardState draft)? onSavePatient;
  final Future<bool> Function(SetupWizardState draft)? onSaveCaregiver;
  final FamilyManagementContext familyContext;
  final FamilyPairingRepository? familyRepository;
  final bool saving;
  final String? saveError;
  final GoogleAuthenticationRepository? authentication;
  final SetupPermissionGateway? permissions;
  final SetupConnectionValidator? checkNightscoutConnection;
  final Future<FamilyChatPreferences?> Function(String uid)?
  loadFamilyChatPreferences;
  final Future<SetupCloudRestoreOffer?> Function(String uid)?
  inspectCloudRestore;
  final Future<String?> Function()? readLocalDataOwner;
  final Future<SetupCloudRestoreResult> Function(
    String uid,
    SetupCloudRestoreOffer offer,
    bool allowReplaceLocalData,
  )?
  restoreCloud;
  final Future<SetupCloudRestoreResult> Function(
    String uid,
    SetupCloudRestoreOffer offer,
  )?
  resetCloud;

  @override
  State<SetupWizard> createState() => SetupWizardViewState();
}

class SetupWizardViewState extends State<SetupWizard>
    with WidgetsBindingObserver {
  late final controller = SetupWizardController(
    widget.initialState,
    familyRepository: widget.familyRepository,
    familyContext: widget.familyContext,
    authentication: widget.authentication,
    permissions: widget.permissions,
    checkNightscoutConnection: widget.checkNightscoutConnection,
    loadFamilyChatPreferences: widget.loadFamilyChatPreferences,
  );
  final _accessCardKeys = <SetupRequirement, GlobalKey>{};
  bool allowExit = false;
  String? _cloudUid;
  String? _cloudCheckedUid;
  SetupCloudRestoreOffer? _cloudOffer;
  bool _cloudVisible = false;
  bool _cloudBusy = false;
  bool _cloudFailed = false;
  bool _cloudStepVisited = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller.refreshPermissions();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) controller.refreshPermissions();
  }

  @override
  void didUpdateWidget(covariant SetupWizard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final restoredOwner = widget.initialState.cloudRestoredChildUid;
    if (restoredOwner != null) {
      controller.state.cloudRestoredChildUid = restoredOwner;
    }
    if (!identical(oldWidget.familyRepository, widget.familyRepository)) {
      controller.updateFamilyRepository(widget.familyRepository);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  void back() {
    FocusScope.of(context).unfocus();
    if (_cloudVisible && _cloudUid == controller.state.googleAccount?.uid) {
      setState(() => _cloudVisible = false);
      return;
    }
    if (controller.state.cloudRestoredChildUid != null &&
        controller.state.cloudRestoredChildUid ==
            controller.state.googleAccount?.uid &&
        controller.state.currentStep == SetupStep.role)
      return;
    controller.back();
  }

  Future<void> checkCloud(String uid) async {
    if (_cloudBusy || widget.inspectCloudRestore == null) return;
    setState(() {
      _cloudBusy = true;
      _cloudUid = uid;
      _cloudFailed = false;
      _cloudOffer = null;
    });
    try {
      final offer = await widget.inspectCloudRestore!(uid);
      if (!mounted || controller.state.googleAccount?.uid != uid) return;
      if (offer == null) {
        _cloudCheckedUid = uid;
        _cloudVisible = false;
        await controller.validateAndNext();
      } else {
        setState(() {
          _cloudOffer = offer;
          _cloudVisible = true;
          _cloudStepVisited = true;
        });
      }
    } catch (_) {
      if (mounted && controller.state.googleAccount?.uid == uid) {
        setState(() {
          _cloudVisible = true;
          _cloudFailed = true;
          _cloudStepVisited = true;
        });
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> continueManual() async {
    if (_cloudBusy) return;
    if (_cloudOffer?.transferPending == true ||
        _cloudOffer?.resetPending == true)
      return;
    controller.state.cloudManualSetup = true;
    if (_cloudOffer?.sharingEnabled == false) {
      controller.state.selectedByMode[SetupDeviceMode.patient]!.remove(
        SetupFeatureId.familyChat,
      );
    }
    _cloudCheckedUid = controller.state.googleAccount?.uid;
    setState(() => _cloudVisible = false);
    await controller.validateAndNext();
  }

  Future<void> resetFromCloud(BuildContext context) async {
    final uid = _cloudUid;
    final offer = _cloudOffer;
    if (_cloudBusy ||
        uid == null ||
        offer?.remoteSourceId == null ||
        widget.resetCloud == null ||
        controller.state.googleAccount?.uid != uid ||
        offer!.transferPending ||
        offer.remoteTransferInProgress)
      return;
    if (!offer.resetPending) {
      final confirmed = await showLocalizedDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.lang.setupCloudReset),
          content: Text(context.lang.setupCloudResetConfirm),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.lang.setupBack),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.lang.setupCloudReset),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          controller.state.googleAccount?.uid != uid)
        return;
    }
    setState(() => _cloudBusy = true);
    try {
      final result = await widget.resetCloud!(uid, offer);
      if (!mounted || controller.state.googleAccount?.uid != uid) return;
      controller.setMode(SetupDeviceMode.patient);
      controller.state.cloudRestoredChildUid = uid;
      controller.state.cloudManualSetup = true;
      if (result.sharingEnabled == false) {
        controller.state.selectedByMode[SetupDeviceMode.patient]!.remove(
          SetupFeatureId.familyChat,
        );
      }
      _cloudCheckedUid = uid;
      setState(() => _cloudVisible = false);
      await controller.validateAndNext();
    } catch (_) {
      if (mounted && controller.state.googleAccount?.uid == uid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.setupCloudResetFailed)),
        );
        setState(() => _cloudBusy = false);
        await checkCloud(uid);
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> restoreFromCloud(BuildContext context) async {
    final uid = _cloudUid;
    final offer = _cloudOffer;
    if (_cloudBusy ||
        uid == null ||
        offer == null ||
        offer.blocksRestore ||
        widget.restoreCloud == null ||
        controller.state.googleAccount?.uid != uid)
      return;
    if ((offer.hasMirror &&
            !offer.alreadyInstalled &&
            (!offer.transferPending ||
                (offer.intentPending && offer.localRecordCount > 0))) ||
        (offer.soloHead != null && offer.localRecordCount > 0)) {
      final confirmed = await showLocalizedDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.lang.setupCloudRestore),
          content: Text(
            (offer.remoteTransferInProgress
                    ? '${context.lang.setupCloudRemoteTransferInProgress}\n\n'
                    : '') +
                (offer.soloHead != null
                    ? context.lang.soloBackupReplaceLocalConfirmBody(
                        offer.localRecordCount,
                      )
                    : offer.localRecordCount > 0
                    ? '${context.lang.familySyncReplaceLocalConfirmBody(offer.localRecordCount)}\n\n${context.lang.setupCloudTransferConfirm}'
                    : context.lang.setupCloudTransferConfirm),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.lang.setupBack),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.lang.setupCloudRestore),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          controller.state.googleAccount?.uid != uid)
        return;
    }
    setState(() => _cloudBusy = true);
    try {
      final result = await widget.restoreCloud!(
        uid,
        offer,
        offer.localRecordCount > 0 && !offer.alreadyInstalled,
      );
      if (!mounted) return;
      if (result.restoredMirror || result.restoredSolo)
        controller.state.cloudRestoredChildUid = uid;
      if (controller.state.googleAccount?.uid != uid) return;
      if (offer.settings != null)
        controller.state.language = applicationLanguageByCode(
          offer.settings!.language.name,
        );
      final synchronization = offer.synchronization;
      if (synchronization != null) {
        controller.applyCloudSynchronizationDraft(
          uid,
          widget.availability.visibleConfigFor(synchronization.config),
          synchronization.nightscoutUrl,
        );
      }
      if (result.restoredMirror || result.restoredSolo) {
        controller.setMode(SetupDeviceMode.patient);
        controller.state.cloudRestoredChildUid = uid;
        if (result.sharingEnabled == false) {
          controller.state.selectedByMode[SetupDeviceMode.patient]!.remove(
            SetupFeatureId.familyChat,
          );
        }
      }
      _cloudCheckedUid = uid;
      setState(() => _cloudVisible = false);
      await controller.validateAndNext();
    } catch (error) {
      // Exception messages can contain identifiers or private record payloads.
      Log.w('FamilyRestore', 'Restore failed (${error.runtimeType})');
      try {
        final owner = await widget.readLocalDataOwner?.call();
        if (mounted && owner != null)
          controller.state.cloudRestoredChildUid = owner;
      } catch (_) {
        // Final setup still rechecks the durable owner before saving.
      }
      if (mounted && controller.state.googleAccount?.uid == uid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is PendingLocalRestoreOperations
                  ? context.lang.setupCloudPendingOperations
                  : context.lang.setupCloudRestoreFailed,
            ),
          ),
        );
        // Refresh both transfer state and the local-data confirmation count.
        setState(() => _cloudBusy = false);
        await checkCloud(uid);
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> exitPreview() async {
    if (widget.onSavePatient != null || !Navigator.of(context).canPop()) {
      controller.goTo(0);
      return;
    }
    setState(() => allowExit = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> skip(BuildContext context) async {
    if (controller.module == SetupModule.nightscout &&
        controller.state.config.usesCloud) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.setupNightscoutCannotSkip)),
      );
      controller.state.moduleIndex = controller.modules
          .indexOf(SetupModule.data)
          .clamp(0, controller.modules.length - 1);
      controller.goTo(SetupStep.configuration.index);
      return;
    }
    final confirmed = await showLocalizedDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.lang.setupSkipTitle),
        content: Text(
          controller.module == SetupModule.nightscout
              ? context.lang.setupSkipNightscoutOptions
              : context.lang.setupSkipDescription,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.lang.setupBack),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.lang.setupSkipConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) controller.skipModule();
  }

  Future<void> next(BuildContext context) async {
    FocusScope.of(context).unfocus();
    final uid = controller.state.googleAccount?.uid;
    if (controller.state.cloudRestoredChildUid != null &&
        controller.state.cloudRestoredChildUid != uid) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.setupChooseAccountFirst)),
      );
      return;
    }
    if (controller.state.currentStep == SetupStep.start &&
        uid != null &&
        _cloudCheckedUid != uid &&
        widget.inspectCloudRestore != null &&
        widget.restoreCloud != null) {
      await checkCloud(uid);
      return;
    }
    if (!isCaregiverOnlyPlatform &&
        controller.state.currentStep == SetupStep.start &&
        controller.authentication != null &&
        !controller.state.signedIn) {
      await controller.continueWithoutGoogle();
      if (!context.mounted ||
          controller.state.signInFailed ||
          controller.state.accountChoice != SetupAccountChoice.local) {
        return;
      }
    }
    final incompleteConfiguration =
        controller.incompleteRequiredConfigurationModule;
    if (controller.state.currentStep == SetupStep.summary &&
        incompleteConfiguration != null) {
      controller.state.moduleIndex = controller.modules.indexOf(
        incompleteConfiguration,
      );
      controller.goTo(SetupStep.configuration.index);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            controller.missingConfiguration.isEmpty
                ? context.lang.setupModuleIncomplete
                : context.lang.setupRequiredFieldsMissing(
                    controller.missingConfiguration
                        .map(context.lang.configurationFieldName)
                        .join(', '),
                  ),
          ),
        ),
      );
      return;
    }
    if (controller.state.currentStep == SetupStep.summary) {
      if (!controller.state.familyChatPreferencesReady) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.lang.familyChatSaveFailed),
            action: SnackBarAction(
              label: context.lang.familyPlanRetry,
              onPressed: controller.retryChatPreferences,
            ),
          ),
        );
        return;
      }
      try {
        if (widget.onSavePatient != null &&
            controller.state.mode == SetupDeviceMode.patient) {
          await widget.onSavePatient!(controller.state);
        } else if (widget.onSaveCaregiver != null &&
            controller.state.mode == SetupDeviceMode.caregiver) {
          await widget.onSaveCaregiver!(controller.state);
        } else {
          await showLocalizedDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(context.lang.setupPreviewFinished),
              content: Text(context.lang.setupLiveConfigurationFinished),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(context.lang.setupUnderstood),
                ),
              ],
            ),
          );
          if (mounted) await exitPreview();
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.lang.familyChatSaveFailed)),
          );
        }
      }
      return;
    }
    if (!await controller.validateAndNext() && context.mounted) {
      if (controller.state.currentStep == SetupStep.access) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !context.mounted) return;
        final missing = controller.missingSystemRequirements.firstOrNull;
        final targetContext = _accessCardKeys[missing]?.currentContext;
        if (targetContext != null) {
          await Scrollable.ensureVisible(
            targetContext,
            duration: const Duration(milliseconds: 250),
            alignment: 0.1,
          );
        }
        if (!mounted || !context.mounted) return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (controller.state.currentStep == SetupStep.start ||
                    controller.state.currentStep == SetupStep.role)
                ? context.lang.setupChooseAccountFirst
                : controller.state.currentStep == SetupStep.access
                ? context.lang.setupPermissionsIncomplete
                : controller.missingConfiguration.any(
                    (field) => field.module == controller.module,
                  )
                ? context.lang.setupRequiredFieldsMissing(
                    controller.missingConfiguration
                        .where((field) => field.module == controller.module)
                        .map(context.lang.configurationFieldName)
                        .join(', '),
                  )
                : context.lang.setupModuleIncomplete,
          ),
        ),
      );
    }
  }

  Widget contentForStep(
    BuildContext context,
  ) => switch (controller.state.currentStep) {
    SetupStep.start => SetupStartStep(
      controller: controller,
      enableProfilePhoto: widget.onSavePatient != null,
    ),
    SetupStep.role => SetupRoleStep(controller: controller),
    SetupStep.features => SetupFeaturesStep(controller: controller),
    SetupStep.access => SetupAccessStep(
      controller: controller,
      accessCardKeys: _accessCardKeys,
    ),
    SetupStep.configuration => switch (controller.module) {
      SetupModule.data => SetupDataModule(
        controller: controller,
        availability: widget.availability,
      ),
      SetupModule.family => SetupFamilyModule(controller: controller),
      SetupModule.mealAdvisor => SetupMealAdvisorModule(controller: controller),
      SetupModule.ai => SetupAiModule(controller: controller),
      SetupModule.activity || SetupModule.lowTreatment =>
        SetupFeatureOptionsModule(controller: controller),
      SetupModule.nightscout => SetupNightscoutModule(controller: controller),
      null => SetupStepHeading(
        title: context.lang.setupModulesEmpty,
        description: context.lang.setupSummaryDescription,
      ),
    },
    SetupStep.summary => SetupSummaryStep(
      controller: controller,
      canSavePatient:
          widget.onSavePatient != null &&
          controller.state.mode == SetupDeviceMode.patient,
    ),
  };

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Localizations.override(
      context: context,
      locale: resolveApplicationLocale(
        controller.state.language,
        systemLocales: WidgetsBinding.instance.platformDispatcher.locales,
      ),
      child: Builder(builder: buildWizard),
    ),
  );

  Widget buildWizard(BuildContext context) {
    final state = controller.state;
    final cloudVisible = _cloudVisible && _cloudUid == state.googleAccount?.uid;
    final cloudStep =
        _cloudStepVisited && _cloudUid == state.googleAccount?.uid;
    final inModule =
        state.currentStep == SetupStep.configuration &&
        controller.module != null;
    final busy =
        widget.saving ||
        _cloudBusy ||
        controller.isValidating ||
        state.signingIn ||
        (!state.familyChatPreferencesReady && !state.familyChatLoadFailed);
    final savePatient =
        widget.onSavePatient != null && state.mode == SetupDeviceMode.patient;
    final header = inModule
        ? context.lang.setupConfigurationProgress(
            state.moduleIndex + 1,
            controller.modules.length,
          )
        : context.lang.setupTitle;
    return PopScope(
      canPop: allowExit || (state.step == 0 && !cloudVisible && !busy),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !busy) back();
      },
      child: Scaffold(
        appBar: AppBar(
          actions: [
            SetupLanguageControl(controller: controller),
            if (widget.onSavePatient == null && Navigator.of(context).canPop())
              IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: exitPreview,
                icon: const Icon(Icons.close),
              ),
          ],
          title: Text(header),
          leading:
              (state.step > 0 || cloudVisible) &&
                  !(state.cloudRestoredChildUid != null &&
                      state.cloudRestoredChildUid == state.googleAccount?.uid &&
                      state.currentStep == SetupStep.role)
              ? IconButton(
                  tooltip: context.lang.setupBack,
                  onPressed: busy ? null : back,
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: FormStepHeader(
                  labels: [
                    context.lang.setupStepStart,
                    if (cloudStep) context.lang.setupCloudStep,
                    context.lang.setupStepRole,
                    context.lang.setupStepFeatures,
                    context.lang.setupStepAccess,
                    inModule
                        ? context.lang.moduleName(controller.module)
                        : context.lang.setupConfigurationStepLabel,
                    context.lang.setupStepDone,
                  ],
                  currentStep: cloudVisible
                      ? 1
                      : state.step + (cloudStep && state.step > 0 ? 1 : 0),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey((state.step, state.moduleIndex, cloudVisible)),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (cloudVisible)
                        SetupCloudRestoreStep(
                          offer: _cloudOffer,
                          failed: _cloudFailed,
                          busy: _cloudBusy,
                          onRestore: () => restoreFromCloud(context),
                          onManual: continueManual,
                          onRetry: () => checkCloud(_cloudUid!),
                          onReset:
                              widget.resetCloud == null ||
                                  _cloudOffer?.remoteSourceId == null
                              ? null
                              : () => resetFromCloud(context),
                        )
                      else
                        contentForStep(context),
                      if (widget.saveError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            widget.saveError!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: cloudVisible
            ? null
            : SetupWizardActions(
                saving: busy,
                onNext:
                    (isCaregiverOnlyPlatform &&
                            state.currentStep == SetupStep.start &&
                            controller.authentication != null &&
                            !state.signedIn) ||
                        (inModule &&
                            controller.module == SetupModule.ai &&
                            !controller.aiSubmission.isReady)
                    ? null
                    : () => next(context),
                onPreviousFeature: inModule && state.moduleIndex > 0
                    ? back
                    : null,
                onSkip: inModule && controller.canSkipCurrentModule
                    ? () => skip(context)
                    : null,
                label:
                    !isCaregiverOnlyPlatform &&
                        state.currentStep == SetupStep.start &&
                        controller.authentication != null &&
                        !state.signedIn
                    ? context.lang.setupContinueWithoutGoogle
                    : state.currentStep == SetupStep.summary
                    ? (savePatient
                          ? context.lang.setupPatientSave
                          : widget.onSaveCaregiver != null
                          ? context.lang.setupCaregiverSave
                          : context.lang.setupFinishPreview)
                    : context.lang.setupNext,
              ),
      ),
    );
  }
}
