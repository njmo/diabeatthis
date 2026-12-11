import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_lifecycle_state_provider.dart';
import '../../../core/drift/database_impl.dart';
import '../../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../../core/firebase/family_mirror_firebase_config.dart';
import '../../l10n/language.dart';
import '../../presentation/dashboard/family_sync_ribbon.dart';
import '../../routing/form_bottom_sheet_route.dart';
import '../family_mirror_status.dart';
import 'family_sync_page.dart';

class FamilyCloudState {
  const FamilyCloudState({required this.enabled, required this.status});
  final bool enabled;
  final FamilyMirrorStatus status;

  @override
  bool operator ==(Object other) =>
      other is FamilyCloudState &&
      other.enabled == enabled &&
      other.status == status;

  @override
  int get hashCode => Object.hash(enabled, status);
}

Future<FamilyCloudState> readChildFamilyCloudState(DatabaseImpl db) async {
  if (typedFamilyMirrorRequested || await usesTypedFamilyMirror(db)) {
    final status = await readFamilyMirrorStatus(db);
    return FamilyCloudState(
      enabled: status != FamilyMirrorStatus.hidden,
      status: status,
    );
  }
  final row = await db
      .customSelect(
        "SELECT enabled,(SELECT CASE WHEN c.owner_uid=i.owner_uid THEN c.state ELSE 'connecting' END FROM family_cloud_connection c WHERE c.singleton=1) AS connection_state FROM family_sync_identity i WHERE singleton=1",
      )
      .getSingle();
  return FamilyCloudState(
    enabled: row.read<int>('enabled') == 1,
    status: row.readNullable<String>('connection_state') == 'disconnected'
        ? FamilyMirrorStatus.failed
        : row.readNullable<String>('connection_state') != 'connected'
        ? FamilyMirrorStatus.syncing
        : await readFamilyMirrorStatus(db),
  );
}

/// This clock only paints local metadata. It never performs Firebase requests.
final childFamilyCloudStateProvider =
    StreamProvider.autoDispose<FamilyCloudState>((ref) async* {
      final db = ref.watch(databaseProvider);
      if (ref.watch(appLifecycleProvider) != AppLifecycleState.resumed) {
        return;
      }
      var last = await readChildFamilyCloudState(db);
      yield last;
      await for (final _ in Stream.periodic(const Duration(seconds: 2))) {
        final next = await readChildFamilyCloudState(db);
        if (next != last) {
          last = next;
          yield next;
        }
      }
    });

class ChildFamilyCloudRibbon extends ConsumerWidget {
  const ChildFamilyCloudRibbon({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(childFamilyCloudStateProvider).asData?.value;
    if (state?.enabled != true) return const SizedBox.shrink();
    final status = state!.status;
    final foreign = status == FamilyMirrorStatus.foreignSource;
    final superseded = status == FamilyMirrorStatus.superseded;
    final shortFailure = foreign
        ? context.lang.familySyncRibbonForeignSource
        : superseded
        ? context.lang.familySyncRibbonSuperseded
        : null;
    final ribbon = FamilySyncRibbon(
      compact: true,
      busy: [
        FamilyMirrorStatus.syncing,
        FamilyMirrorStatus.waiting,
      ].contains(status),
      failed: [
        FamilyMirrorStatus.failed,
        FamilyMirrorStatus.blocked,
        FamilyMirrorStatus.foreignSource,
        FamilyMirrorStatus.superseded,
      ].contains(status),
      ready: true,
      failureIcon: foreign || superseded
          ? Icons.phonelink_setup_outlined
          : Icons.person_off_outlined,
      syncIcon: Icons.cloud_upload_outlined,
      busyLabel: context.lang.childCloudSyncing,
      readyLabel: context.lang.childCloudSynced,
      failureLabel: shortFailure ?? context.lang.childCloudUnavailable,
      shortFailureLabel: shortFailure,
    );
    if (!foreign && !superseded) return ribbon;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showFormBottomSheet<void>(context, const FamilySyncPage()),
      child: ribbon,
    );
  }
}
