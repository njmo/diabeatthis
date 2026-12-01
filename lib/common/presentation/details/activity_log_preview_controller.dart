import '../../../features/activity/presentation/models/activity_log_page_state.dart';

class ActivityLogPreviewController {
  const ActivityLogPreviewController(
    this.state, {
    this.showAnalysis = false,
    this.showRecordedSettings = false,
    this.canUseLocalActions = false,
    this.onOpenActivity,
  });

  final ActivityLogPageState state;
  final bool showAnalysis;
  final bool showRecordedSettings;
  final bool canUseLocalActions;
  final void Function()? onOpenActivity;
}
