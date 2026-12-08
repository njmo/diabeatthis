import 'package:flutter/material.dart';

import '../../../../../common/l10n/language.dart';
import '../setup_cloud_restore.dart';
import '../widgets/setup_icon_bubble.dart';
import '../widgets/setup_step_heading.dart';

class SetupCloudRestoreStep extends StatelessWidget {
  const SetupCloudRestoreStep({
    super.key,
    required this.offer,
    required this.failed,
    required this.busy,
    required this.onRestore,
    required this.onManual,
    required this.onRetry,
    this.onReset,
  });

  final SetupCloudRestoreOffer? offer;
  final bool failed;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onManual;
  final VoidCallback onRetry;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SetupStepHeading(
          title: failed ? lang.setupCloudStep : lang.setupCloudTitle,
          description: failed
              ? lang.setupCloudCheckFailed
              : lang.setupCloudDescription,
        ),
        const SizedBox(height: 20),
        if (offer != null && !offer!.resetPending) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SetupIconBubble(icon: Icons.cloud_done_outlined),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          lang.setupCloudRestore,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        if (offer!.soloHead != null)
                          Text(lang.soloBackupDescription),
                        if (offer!.hasMirror)
                          Text(lang.setupCloudMirrorDescription),
                        if (offer!.soloHead != null)
                          Text(
                            lang.setupCloudRecordCount(
                              offer!.soloHead!.recordCount,
                            ),
                          )
                        else if (offer!.remoteRecordCount != null)
                          Text(
                            lang.familySyncCountsAtLeast(
                              offer!.remoteRecordCount!,
                            ),
                          ),
                        if (offer!.transferPending)
                          Text(lang.familySyncTransferPendingDescription)
                        else if (offer!.remoteTransferInProgress)
                          Text(lang.setupCloudRemoteTransferInProgress),
                        if (offer!.blocksRestore)
                          Text(lang.setupCloudEmptyCopy),
                        if (offer!.settings != null)
                          Text(lang.setupCloudSettingsDescription),
                        if (offer!.synchronization != null)
                          Text(lang.setupCloudSynchronizationDescription),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('setup-cloud-restore'),
            onPressed: busy || offer!.blocksRestore ? null : onRestore,
            icon: const Icon(Icons.cloud_download_outlined),
            label: Text(
              offer!.transferPending
                  ? lang.familySyncTransferResume
                  : lang.setupCloudRestore,
            ),
          ),
        ],
        if (failed || offer?.remoteTransferInProgress == true) ...[
          OutlinedButton.icon(
            onPressed: busy ? null : onRetry,
            icon: const Icon(Icons.refresh),
            label: Text(lang.familyPlanRetry),
          ),
          const SizedBox(height: 8),
        ],
        if (onReset != null &&
            offer?.hasMirror == true &&
            offer?.transferPending != true &&
            offer?.remoteTransferInProgress != true) ...[
          OutlinedButton.icon(
            key: const ValueKey('setup-cloud-reset'),
            onPressed: busy ? null : onReset,
            icon: const Icon(Icons.restart_alt),
            label: Text(
              offer?.resetPending == true
                  ? lang.setupCloudResetResume
                  : lang.setupCloudReset,
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (offer?.resetPending != true && offer?.transferPending != true)
          OutlinedButton(
            key: const ValueKey('setup-cloud-manual'),
            onPressed: busy ? null : onManual,
            child: Text(lang.setupCloudManual),
          ),
        const SizedBox(height: 8),
        if (offer?.resetPending != true && offer?.transferPending != true)
          Text(
            lang.setupCloudManualDescription,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (busy) ...[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
      ],
    );
  }
}
