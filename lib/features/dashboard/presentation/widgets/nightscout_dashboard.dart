import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/app_mode/application_device_mode.dart';
import '../../../../common/family_sync/presentation/child_family_cloud_ribbon.dart';
import '../../../../common/presentation/dashboard/nightscout_panel_view.dart';
import '../../../../core/domain/model/device_status.dart';
import '../../../../core/domain/model/glucose.dart';
import '../../../../foreground/providers/blood_sugar_value_provider.dart';
import '../../data/providers/blood_sugar_readings_list_provider.dart';
import '../../data/providers/device_status_ui_provider.dart';
import '../../data/providers/time_now_provider.dart';
import '../../data/utils/nightscout_utils.dart';
import '../controllers/dashboard_controller.dart';
import 'dashboard_glucose_reading.dart';
import 'device_status_dashboard.dart';
import 'glucose_dashboard.dart';

class NightscoutPanel extends ConsumerWidget {
  const NightscoutPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref
        .watch(dashboardControllerProvider(ApplicationDeviceMode.patient))
        .permissions;
    final deviceStatusValue = ref.watch(deviceStatusUiProvider);
    final liveGlucose = ref.watch(bloodSugarValueProvider);
    final history = ref.watch(bloodSugarReadingsListProvider).asData?.value;
    final historicalGlucose = history?.firstOrNull;
    final glucoseValue =
        liveGlucose == null ||
            historicalGlucose != null &&
                historicalGlucose.date.isAfter(liveGlucose.date)
        ? historicalGlucose
        : liveGlucose;
    final timeNowStream = ref.watch(timeNowProvider);

    final readingDate = glucoseValue?.date;
    final lastUpdate = timeNowStream
        .whenData(
          (data) => readingDate == null ? null : data.difference(readingDate),
        )
        .value;

    return DashboardNightscoutPanel(
      syncRibbon: const ChildFamilyCloudRibbon(),
      lastUpdate: readingDate == null
          ? null
          : formatAgo(lastUpdate ?? Duration.zero),
      deviceStatus: deviceStatusValue,
      glucose: glucoseValue,
      history: history,
      showLocalLowTreatmentSuggestion: permissions.canRecordLowTreatment,
      useDeviceGlucose: true,
    );
  }
}

class DashboardNightscoutPanel extends StatelessWidget {
  const DashboardNightscoutPanel({
    super.key,
    required this.glucose,
    required this.deviceStatus,
    required this.history,
    required this.lastUpdate,
    required this.syncRibbon,
    required this.showLocalLowTreatmentSuggestion,
    required this.useDeviceGlucose,
    this.readingIsOld,
    this.footer,
  });

  final Glucose? glucose;
  final DeviceStatus? deviceStatus;
  final List<Glucose>? history;
  final String? lastUpdate;
  final Widget syncRibbon;
  final bool showLocalLowTreatmentSuggestion;
  final bool useDeviceGlucose;
  final bool? readingIsOld;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final status = deviceStatus;
    final reading = glucose;
    return NightscoutPanelView(
      syncRibbon: syncRibbon,
      lastUpdate: lastUpdate,
      footer: footer,
      readings: status != null
          ? DeviceStatusDashboard(
              deviceStatus: status,
              glucose: reading,
              readings: history,
              showLocalLowTreatmentSuggestion: showLocalLowTreatmentSuggestion,
              useDeviceGlucose: useDeviceGlucose,
              readingIsOld: readingIsOld,
            )
          : reading != null
          ? GlucoseDashboard(glucose: reading, readings: history)
          : DashboardGlucoseReading(
              value: null,
              readings: history,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              trendIcon: null,
            ),
    );
  }
}
