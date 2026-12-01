import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../common/presentation/dashboard/family_sync_ribbon.dart';
import '../../../../common/presentation/dashboard/glucose_freshness.dart';
import '../../../dashboard/data/providers/time_now_provider.dart';
import '../../../dashboard/data/utils/nightscout_utils.dart';
import '../../../dashboard/presentation/widgets/nightscout_dashboard.dart';
import '../../../low_treatment/domain/models/aaps_carbs_request_signal.dart';
import '../../../low_treatment/domain/use_cases/evaluate_aaps_carbs_request_use_case.dart';
import '../../../low_treatment/presentation/widgets/low_treatment_suggestion_card.dart';
import '../../data/caregiver_visible_state_provider.dart';

class CaregiverNightscoutPanel extends ConsumerWidget {
  const CaregiverNightscoutPanel({
    super.key,
    this.syncBusy = false,
    this.syncFailed = false,
    this.syncReady = false,
    this.onLowTreatment,
  });
  final bool syncBusy;
  final bool syncFailed;
  final bool syncReady;
  final VoidCallback? onLowTreatment;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(caregiverVisibleStateProvider).snapshot;
    final readings = snapshot?.readings ?? [];
    final glucose = snapshot?.latestGlucose;
    final device = snapshot?.deviceStatus;
    final now = ref.watch(timeNowProvider).asData?.value ?? DateTime.now();
    final request = const EvaluateAapsCarbsRequestUseCase()(
      status: device,
      glucose: readings,
      now: now,
    );
    return DashboardNightscoutPanel(
      syncRibbon: FamilySyncRibbon(
        compact: true,
        busy: syncBusy,
        failed: syncFailed,
        ready: syncReady,
      ),
      lastUpdate: glucose == null
          ? null
          : formatAgo(now.difference(glucose.date)),
      deviceStatus: device,
      glucose: glucose,
      history: readings,
      showLocalLowTreatmentSuggestion: false,
      useDeviceGlucose: false,
      readingIsOld: dashboardGlucoseIsStale(glucose?.date, now),
      footer:
          request.type == AapsCarbsRequestSignalType.positive &&
              device != null &&
              onLowTreatment != null
          ? LowTreatmentSuggestionCard(
              carbsReq: device.carbsReq,
              carbsReqWithin: device.carbsReqWithin,
              onAdd: onLowTreatment!,
            )
          : null,
    );
  }
}
