import '../../data/account_cloud_settings.dart';
import '../../data/account_cloud_sync_settings.dart';
import '../../../../common/family_sync/solo_mirror_snapshot.dart';

/// Server-confirmed information shown before making any changes to the phone.
class SetupCloudRestoreOffer {
  const SetupCloudRestoreOffer({
    required this.hasMirror,
    required this.localRecordCount,
    this.settings,
    this.synchronization,
    this.soloHead,
    this.alreadyInstalled = false,
    this.transferPending = false,
    this.intentPending = false,
    this.sharingEnabled,
    this.remoteSourceId,
    this.resetPending = false,
    this.remoteRecordCount,
    this.remoteTransferInProgress = false,
  });

  final bool hasMirror;
  final int localRecordCount;
  final AccountCloudSettings? settings;
  final AccountCloudSyncSettings? synchronization;
  final SoloMirrorHead? soloHead;
  final bool alreadyInstalled;
  final bool transferPending;
  final bool intentPending;
  final bool? sharingEnabled;
  final String? remoteSourceId;
  final bool resetPending;
  final int? remoteRecordCount;
  final bool remoteTransferInProgress;

  bool get blocksRestore =>
      !transferPending &&
      !alreadyInstalled &&
      localRecordCount > 0 &&
      (soloHead?.recordCount ?? remoteRecordCount) == 0;
}

class SetupCloudRestoreResult {
  const SetupCloudRestoreResult({
    this.restoredMirror = false,
    this.restoredSolo = false,
    this.sharingEnabled,
  });

  final bool restoredMirror;
  final bool restoredSolo;
  final bool? sharingEnabled;
}
