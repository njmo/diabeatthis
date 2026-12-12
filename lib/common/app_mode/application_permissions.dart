import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'application_device_mode.dart';

/// Static write permissions of an application role. Both roles can read
/// through their normal data source and its existing access scope.
class ApplicationPermissions {
  const ApplicationPermissions({
    this.canCreateMeal = false,
    this.canDeleteMeal = false,
    this.canRecordPastMeal = false,
    this.canCreateIngredient = false,
    this.canEditIngredient = false,
    this.canCreateActivity = false,
    this.canEditActivity = false,
    this.canLogActivity = false,
    this.canDeleteActivityLog = false,
    this.canDeleteActivityOccurrence = false,
    this.canManageActivityOccurrence = false,
    this.canCreateActivitySchedule = false,
    this.canUpdateActivitySchedule = false,
    this.canSetActivityScheduleEnabled = false,
    this.canReplaceQuickTreatmentItems = false,
    this.canEditMeal = false,
    this.canControlMeal = false,
    this.canRecordLowTreatment = false,
    this.canRequestLowTreatment = false,
    this.canStartActivity = false,
    this.canControlActivity = false,
    this.canStopTemporaryTarget = false,
    this.canAttachMealToTemporaryTarget = false,
    this.canSummarizeActivity = false,
    this.canPlanActivity = false,
    this.canRecordStress = false,
    this.canReviewDay = false,
    this.canLinkMealToCalculatorEntry = false,
    this.canAssignMealPhotoIngredient = false,
    this.canStartQuickMeal = false,
  });

  static const child = ApplicationPermissions(
    canCreateMeal: true,
    canEditMeal: true,
    canControlMeal: true,
    canDeleteMeal: true,
    canRecordPastMeal: true,
    canCreateIngredient: true,
    canEditIngredient: true,
    canCreateActivity: true,
    canEditActivity: true,
    canLogActivity: true,
    canDeleteActivityLog: true,
    canDeleteActivityOccurrence: true,
    canManageActivityOccurrence: true,
    canCreateActivitySchedule: true,
    canUpdateActivitySchedule: true,
    canSetActivityScheduleEnabled: true,
    canReplaceQuickTreatmentItems: true,
    canPlanActivity: true,
    canRecordLowTreatment: true,
    canStartActivity: true,
    canControlActivity: true,
    canStopTemporaryTarget: true,
    canAttachMealToTemporaryTarget: true,
    canSummarizeActivity: true,
    canRecordStress: true,
    canReviewDay: true,
    canLinkMealToCalculatorEntry: true,
    canAssignMealPhotoIngredient: true,
    canStartQuickMeal: true,
  );
  static const caregiver = ApplicationPermissions(
    canCreateMeal: true,
    canEditMeal: true,
    canCreateIngredient: true,
    canRequestLowTreatment: true,
    canPlanActivity: true,
    canCreateActivity: true,
    canEditActivity: true,
    canLogActivity: true,
    canManageActivityOccurrence: true,
    canCreateActivitySchedule: true,
    canUpdateActivitySchedule: true,
    canSetActivityScheduleEnabled: true,
    canReplaceQuickTreatmentItems: true,
  );

  final bool canCreateMeal;
  final bool canDeleteMeal;
  final bool canRecordPastMeal;
  final bool canCreateIngredient;
  final bool canEditIngredient;
  final bool canCreateActivity;
  final bool canEditActivity;
  final bool canLogActivity;
  final bool canDeleteActivityLog;
  final bool canDeleteActivityOccurrence;
  final bool canManageActivityOccurrence;
  final bool canCreateActivitySchedule;
  final bool canUpdateActivitySchedule;
  final bool canSetActivityScheduleEnabled;
  final bool canReplaceQuickTreatmentItems;
  final bool canEditMeal;
  final bool canControlMeal;
  final bool canRecordLowTreatment;
  final bool canRequestLowTreatment;
  final bool canStartActivity;
  final bool canControlActivity;
  final bool canStopTemporaryTarget;
  final bool canAttachMealToTemporaryTarget;
  final bool canSummarizeActivity;
  final bool canPlanActivity;
  final bool canRecordStress;
  final bool canReviewDay;
  final bool canLinkMealToCalculatorEntry;
  final bool canAssignMealPhotoIngredient;
  final bool canStartQuickMeal;

  bool canSubmitFamilyPlan(String operation) => switch (operation) {
    'createMeal' => canCreateMeal,
    'updateMeal' => canEditMeal,
    'planActivity' => canPlanActivity,
    'logActivity' || 'recordActivityHistory' => canLogActivity,
    'confirmActivity' ||
    'moveActivity' ||
    'skipActivity' => canManageActivityOccurrence,
    'createIngredient' => canCreateIngredient,
    'createActivity' => canCreateActivity,
    'updateActivity' => canEditActivity,
    'createActivitySchedule' => canCreateActivitySchedule,
    'updateActivitySchedule' => canUpdateActivitySchedule,
    'setActivityScheduleEnabled' => canSetActivityScheduleEnabled,
    'replaceQuickTreatmentItems' => canReplaceQuickTreatmentItems,
    _ => false,
  };
}

final permissionsForRoleProvider =
    Provider.family<ApplicationPermissions, ApplicationDeviceMode>(
      (ref, role) => switch (role) {
        ApplicationDeviceMode.patient => ApplicationPermissions.child,
        ApplicationDeviceMode.caregiver => ApplicationPermissions.caregiver,
      },
    );

final permissionsProvider = Provider<ApplicationPermissions>((ref) {
  final role = ref.watch(applicationDeviceModeProvider).asData?.value;
  return role == null
      ? const ApplicationPermissions()
      : ref.watch(permissionsForRoleProvider(role));
});
