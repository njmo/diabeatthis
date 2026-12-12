import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/language.dart';
import '../../privacy/data_consent.dart';
import '../../privacy/data_consent_dialog.dart';
import '../../../core/drift/family_sync/import_child_mirror_restore.dart';
import '../solo_mirror_backup_provider.dart';
import '../solo_mirror_snapshot.dart';

/// Private cloud backup for accounts without a family. No background upload.
class SoloBackupPanel extends ConsumerStatefulWidget {
  const SoloBackupPanel({
    super.key,
    required this.uid,
    this.allowCreateAndRestore = true,
  });
  final String uid;
  final bool allowCreateAndRestore;
  @override
  ConsumerState<SoloBackupPanel> createState() => _SoloBackupPanelState();
}

class _SoloBackupPanelState extends ConsumerState<SoloBackupPanel> {
  SoloMirrorHead? head;
  bool available = false;
  bool deleteOnly = true;
  bool busy = true;
  bool cleanupPending = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() => busy = true);
    try {
      final service = ref.read(soloMirrorBackupProvider);
      if (service == null) return;
      var canRestore = false;
      SoloMirrorHead? snapshot;
      if (widget.allowCreateAndRestore) {
        try {
          snapshot = await service.probe(widget.uid);
          canRestore = true;
        } catch (_) {
          // Membership or local scope may forbid creation/restoration.
        }
      }
      if (!canRestore) snapshot = await service.probeForDeletion(widget.uid);
      if (mounted)
        setState(() {
          available = true;
          deleteOnly = !canRestore;
          head = snapshot;
        });
    } catch (_) {
      if (mounted) setState(() => available = false);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> backup() async {
    final service = ref.read(soloMirrorBackupProvider);
    if (service == null || busy || !available || deleteOnly) return;
    if (!await ensureDataConsent(context, DataConsentScope.backup) || !mounted) {
      return;
    }
    final expected = head;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.lang.soloBackupTitle),
        content: Text(
          expected == null
              ? dialogContext.lang.soloBackupConfirm
              : '${dialogContext.lang.soloBackupConfirm}\n\n${dialogContext.lang.soloBackupReplaceWarning}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.lang.soloBackupCreate),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      final result = await service.backupWithCleanup(
        uid: widget.uid,
        expectedHead: expected,
        userConfirmed: true,
      );
      if (mounted)
        setState(() {
          head = result.head;
          cleanupPending = !result.cleanup.complete;
        });
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.lang.familySyncFailed)));
    } finally {
      if (mounted) await load();
    }
  }

  Future<void> restore() async {
    final service = ref.read(soloMirrorBackupProvider);
    final expected = head;
    if (service == null || expected == null || busy || !available || deleteOnly)
      return;
    final int count;
    try {
      count = await countLocalChildUserRecords(service.db);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.lang.familySyncFailed)));
      return;
    }
    if (!mounted || busy || head != expected) return;
    if (count > 0 && expected.recordCount == 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.lang.setupCloudEmptyCopy)));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.lang.setupCloudRestore),
        content: Text(
          count > 0
              ? dialogContext.lang.soloBackupReplaceLocalConfirmBody(count)
              : dialogContext.lang.soloBackupRestoreConfirm,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.lang.setupCloudRestore),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      await service.restore(
        uid: widget.uid,
        expectedHead: expected,
        userConfirmed: true,
        allowReplaceLocalData: count > 0,
        requireIdle: true,
      );
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.soloBackupRestoreSuccess)),
        );
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is PendingLocalRestoreOperations
                  ? context.lang.setupCloudPendingOperations
                  : context.lang.soloBackupRestoreFailed,
            ),
          ),
        );
    } finally {
      if (mounted) await load();
    }
  }

  Future<void> delete() async {
    final service = ref.read(soloMirrorBackupProvider);
    if (service == null || busy || !available) return;
    final expected = head;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.lang.soloBackupDelete),
        content: Text(dialogContext.lang.soloBackupDeleteConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.lang.soloBackupDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      final result = await service.delete(
        uid: widget.uid,
        expectedHead: expected,
        userConfirmed: true,
      );
      if (mounted) setState(() => cleanupPending = !result.complete);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.lang.familySyncFailed)));
    } finally {
      if (mounted) await load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!available) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (deleteOnly
                  ? context.lang.soloBackupOldTitle
                  : context.lang.soloBackupTitle),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              deleteOnly
                  ? context.lang.soloBackupOldDescription
                  : context.lang.soloBackupDescription,
            ),
            if (head != null)
              Text(context.lang.familySyncCounts(head!.recordCount, 0)),
            if (!deleteOnly)
              FilledButton.icon(
                onPressed: busy ? null : backup,
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text(context.lang.soloBackupCreate),
              ),
            if (!deleteOnly && head != null)
              OutlinedButton.icon(
                onPressed: busy ? null : restore,
                icon: const Icon(Icons.cloud_download_outlined),
                label: Text(context.lang.setupCloudRestore),
              ),
            if (cleanupPending) Text(context.lang.soloBackupCleanupPending),
            TextButton.icon(
              onPressed: busy ? null : delete,
              icon: const Icon(Icons.delete_outline),
              label: Text(context.lang.soloBackupDelete),
            ),
          ],
        ),
      ),
    );
  }
}
