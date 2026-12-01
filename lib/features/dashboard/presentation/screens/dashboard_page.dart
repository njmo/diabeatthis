import 'package:auto_route/auto_route.dart';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/app_mode/application_device_mode_loading.dart';
import '../../../../common/auth/google_authentication_providers.dart';
import '../../../../common/family/family_providers.dart';
import '../../../../common/family/presentation/family_management_page.dart';
import '../../../../common/family_sync/family_planning_view.dart';
import '../../../../common/family_sync/presentation/family_planning_actions.dart';
import '../../../../common/family_sync/presentation/family_planning_page.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/presentation/dashboard/dashboard_home_view.dart';
import '../../../../common/presentation/dashboard/dashboard_shell.dart';
import '../../../../common/routing/form_bottom_sheet_route.dart';
import '../../../../core/data/provider/parent_controller_provider.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../../../debug/debug_treatment_fab.dart';
import '../../../caregiver/presentation/widgets/caregiver_data_error_notice.dart';
import '../../../caregiver/presentation/widgets/caregiver_day_view.dart';
import '../../../caregiver/presentation/widgets/caregiver_nightscout_panel.dart';
import '../../../day_analysis/presentation/widgets/day_summary_status.dart';
import '../../../day_analysis/presentation/widgets/today_page.dart';
import '../../../family_chat/presentation/family_chat_page.dart';
import '../../../management/presentation/widgets/collection_content.dart';
import '../../../meals/presentation/widgets/meal_list_today.dart';
import '../controllers/dashboard_controller.dart';
import '../widgets/dashboard_fab.dart';
import '../widgets/dashboard_status_card.dart';
import '../widgets/nightscout_dashboard.dart';
import '../widgets/parent_dashboard_fab.dart';

@RoutePage()
class DashboardPage extends HookConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final destination = useState(0);
    final dayDate = useState<DateTime?>(null);
    final dayRevision = useState(0);
    final historyCategory = useState(0);
    final catalogCategory = useState(0);
    final isCollection = destination.value >= 2;
    final category = destination.value == 2 ? historyCategory : catalogCategory;
    final planningOpen = useRef(false);
    final lowTreatmentOpen = useRef(false);

    final mode = ref.watch(applicationDeviceModeProvider);
    if (mode.isLoading || mode.hasError || mode.asData == null) {
      return const ApplicationDeviceModeLoading();
    }
    final role = mode.asData!.value;
    final controller = ref.watch(dashboardControllerProvider(role));
    final caregiver = role == ApplicationDeviceMode.caregiver;
    final scope = caregiver && destination.value == 1
        ? ref.watch(appDatabaseScopeProvider)
        : null;
    final parentModeEnabled = !caregiver && ref.watch(parentModeProvider);
    final uid = caregiver
        ? ref.watch(googleAccountProvider).asData?.value?.uid
        : null;
    final pending = uid == null
        ? null
        : ref.watch(secureFamilyStatusProvider(uid)).asData?.value.pending;
    final view = switch (destination.value) {
      0 || 1 => FamilyPlanningView.home,
      2 =>
        category.value == 0
            ? FamilyPlanningView.meals
            : FamilyPlanningView.activities,
      _ =>
        category.value == 0
            ? FamilyPlanningView.ingredients
            : FamilyPlanningView.activityCatalog,
    };

    Future<void> requestLowTreatment() async {
      if (lowTreatmentOpen.value) return;
      lowTreatmentOpen.value = true;
      try {
        await showFamilyLowTreatmentFromDashboard(context, ref);
      } finally {
        lowTreatmentOpen.value = false;
      }
    }

    Future<void> openFamilyPlanning(
      Future<void> Function(FamilyPlanningActions) action, {
      required FamilyPlanningPurpose purpose,
    }) async {
      if (planningOpen.value) return;
      planningOpen.value = true;
      try {
        await FamilyPlanningActions.open(
          context,
          ref,
          uid,
          action,
          purpose: purpose,
        );
      } finally {
        planningOpen.value = false;
      }
    }

    return DashboardShell(
      destination: destination.value,
      secondaryAction: !caregiver && kDebugMode
          ? const DebugTreatmentFab()
          : null,
      dayStatus: caregiver
          ? null
          : DaySummaryStatus(
              date: dayDate.value ?? DateUtils.dateOnly(clock.now().toLocal()),
            ),
      category: category.value,
      onDestination: (value) => destination.value = value,
      onCategory: (value) => category.value = value,
      actions: parentModeEnabled
          ? const ParentDashboardFAB()
          : DashboardFAB(
              submitMealPhoto: caregiver
                  ? () => openFamilyPlanning(
                      (actions) => actions.planFromPhoto(),
                      purpose: FamilyPlanningPurpose.planMealFromPhoto,
                    )
                  : null,
              submitMeal: caregiver
                  ? () => openFamilyPlanning(
                      (actions) => actions.edit('createMeal'),
                      purpose: FamilyPlanningPurpose.createMeal,
                    )
                  : null,
              submitActivity: caregiver
                  ? () => openFamilyPlanning(
                      (actions) => actions.edit('planActivity'),
                      purpose: FamilyPlanningPurpose.planActivity,
                    )
                  : null,
              requestLowTreatment: controller.permissions.canRequestLowTreatment
                  ? requestLowTreatment
                  : null,
            ),
      body: SafeArea(
        top: !caregiver,
        left: !caregiver,
        right: !caregiver,
        bottom: false,
        child: Column(
          children: [
            if (caregiver && pending != null)
              MaterialBanner(
                content: Text(context.lang.familyApprovalTitle),
                actions: [
                  TextButton(
                    onPressed: () => showFormBottomSheet<void>(
                      context,
                      const FamilyManagementPage(),
                      initialContentHeight: 240,
                    ),
                    child: Text(context.lang.familyManageAction),
                  ),
                ],
              ),
            Expanded(
              child: destination.value == 1
                  ? caregiver
                        ? CaregiverDayView(
                            date:
                                dayDate.value ??
                                DateUtils.dateOnly(clock.now().toLocal()),
                            today: DateUtils.dateOnly(clock.now().toLocal()),
                            onDateSelected: (date) => dayDate.value = date,
                            onRefresh: () async => dayRevision.value++,
                            owner: scope?.child,
                            source: scope?.source,
                            revision: dayRevision.value,
                          )
                        : TodayPage(
                            initialDate: dayDate.value,
                            onDateSelected: (date) => dayDate.value = date,
                          )
                  : caregiver
                  ? FamilyPlanningPage(
                      embedded: true,
                      view: view,
                      headerBuilder: destination.value == 0
                          ? (busy, failed, ready) => Column(
                              children: [
                                const CaregiverDataErrorNotice(),
                                CaregiverNightscoutPanel(
                                  syncBusy: busy,
                                  syncFailed: failed,
                                  syncReady: ready,
                                  onLowTreatment:
                                      controller
                                          .permissions
                                          .canRequestLowTreatment
                                      ? requestLowTreatment
                                      : null,
                                ),
                              ],
                            )
                          : null,
                    )
                  : isCollection
                  ? CollectionContent(
                      history: destination.value == 2,
                      selectedIndex: category.value,
                    )
                  : const DashboardHomeView(
                      children: [
                        NightscoutPanel(),
                        DashboardStatusCard(),
                        SizedBox(height: 8),
                        MealListToday(),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
