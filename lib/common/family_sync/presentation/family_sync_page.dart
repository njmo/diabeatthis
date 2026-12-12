import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../../core/data_sources/firestore/firestore_family_mirror_reader.dart';
import '../../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../../core/drift/family_sync/import_child_mirror_restore.dart';
import '../../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../app_mode/application_device_mode.dart';
import '../../auth/google_authentication_providers.dart';
import '../../family/family_providers.dart';
import '../../l10n/language.dart';
import '../../privacy/data_consent.dart';
import '../../privacy/data_consent_dialog.dart';
import '../../privacy/family_sharing_enabled_dialog.dart';
import '../enable_initial_family_sharing.dart';
import '../family_mirror_integration.dart';
import '../remote_database_provider.dart';
import '../request_family_mirror_sync.dart';
import '../restore_child_from_cloud_use_case.dart';
import '../reset_child_cloud_mirror_use_case.dart';
import 'family_sync_labels.dart';
import 'family_stress_consent_tile.dart';
import 'family_stress_history_page.dart';
import 'solo_backup_panel.dart';

class FamilySyncPage extends ConsumerStatefulWidget {
  const FamilySyncPage({super.key});
  @override
  ConsumerState<FamilySyncPage> createState() => FamilySyncPageState();
}

class FamilySyncPageState extends ConsumerState<FamilySyncPage>
    with WidgetsBindingObserver {
  Timer? timer;
  StreamSubscription? signal;
  StreamSubscription? publishedGrant;
  bool refreshAfterGrantChange = false;
  bool busy = false;
  bool restoring = false;
  bool pendingReset = false;
  bool transferPending = false;
  bool enabled = false;
  bool typedTransport = false;
  TypedFamilyMirrorScope? consentScope;
  bool pendingClosure = false;
  bool failed = false;
  bool active = true;
  int revision = 0;
  String? conflictState;
  String? listeningUid;
  String? loadedUid;
  Map<String, ({int records, int pending})> counts = {};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => start());
  }

  void start() => unawaited(_start());

  Future<void> _start() async {
    if (!mounted || !active) return;
    timer?.cancel();
    final mode = await ref.read(applicationDeviceModeProvider.future);
    if (!mounted || !active) return;
    await refresh();
    if (!mounted || !active) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    listeningUid = uid;
    unawaited(signal?.cancel());
    unawaited(publishedGrant?.cancel());
    // The child page reads local status only; the publisher runtime owns
    // server watches and retries, avoiding a second remote polling loop.
    if (uid != null && mode == ApplicationDeviceMode.caregiver) {
      signal = watchFamilyMirrorSource(FirebaseFirestore.instance, uid).listen(
        (event) {
          if (!event.metadata.isFromCache) unawaited(refresh());
        },
        onError: (Object error) {
          if (mounted) {
            setState(() {
              revision++;
              failed = true;
              counts = {};
              loadedUid = null;
            });
            timer?.cancel();
            timer = Timer(const Duration(seconds: 15), start);
          }
        },
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) {
      start();
    } else {
      revision++;
      timer?.cancel();
      unawaited(signal?.cancel());
      unawaited(publishedGrant?.cancel());
    }
  }

  @override
  void dispose() {
    revision++;
    timer?.cancel();
    unawaited(signal?.cancel());
    unawaited(publishedGrant?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> refresh({bool upload = false}) async {
    if (!mounted || busy || !active) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final currentRevision = revision;
    var reportedFailure = false;
    setState(() => busy = true);
    try {
      final mode = await ref.read(applicationDeviceModeProvider.future);
      if (mode == ApplicationDeviceMode.patient) {
        final db = ref.read(databaseProvider);
        final typed = await usesTypedFamilyMirror(db);
        final settings = await db
            .customSelect(
              'SELECT * FROM family_sync_identity WHERE singleton=1',
            )
            .getSingle();
        if (upload) await requestFamilyMirrorSync(db);
        final rows = await db.customSelect('''
          SELECT kind, SUM(is_deleted=0) AS records,
            SUM(is_synced=0) AS pending,
            SUM(is_synced=0 AND rejected_token IS token) AS blocked
          FROM typed_family_mirror_changes GROUP BY kind
          ''').get();
        final awaiting = await TypedFamilyMirrorStore(
          db,
        ).hasPendingClosure(uid);
        final currentScope = await TypedFamilyMirrorStore(db).readScope(uid);
        final durableTransferPending = await ref
            .read(restoreChildFromCloudUseCaseProvider)
            .hasPendingLocalTransfer(uid);
        final resetIntent = await ref
            .read(resetChildCloudMirrorUseCaseProvider)
            .pendingRemoteSourceId(uid);
        if (!mounted ||
            currentRevision != revision ||
            FirebaseAuth.instance.currentUser?.uid != uid) {
          return;
        }
        reportedFailure =
            reportedFailure || rows.any((row) => row.read<int>('blocked') > 0);
        enabled =
            settings.readNullable<String>('owner_uid') == uid &&
            settings.read<int>('enabled') == 1;
        conflictState = settings.readNullable<String>('owner_uid') == uid
            ? settings.readNullable<String>('conflict_state')
            : null;
        transferPending =
            durableTransferPending ||
            (settings.readNullable<String>('owner_uid') == uid &&
                (settings
                        .readNullable<String>('conflict_remote_source_id')
                        ?.startsWith('restore:') ??
                    false));
        typedTransport = typed;
        consentScope = currentScope;
        pendingClosure = awaiting;
        pendingReset = resetIntent != null;
        counts = {
          for (final row in rows)
            row.read<String>('kind'): (
              records: row.read<int>('records'),
              pending: row.read<int>('pending'),
            ),
        };
      } else if (ref
              .read(
                remoteDatabaseProvider(ref.read(remoteDatabaseConfigProvider)),
              )
              ?.canPublish ==
          true) {
        final reader = FirestoreFamilyMirrorReader(
          FirebaseFirestore.instance,
          () => FirebaseAuth.instance.currentUser?.uid,
        );
        final published = await reader.readPublishedCounts(
          account: uid,
          kinds: familyMirrorIntegrations.map(
            (integration) => integration.kind,
          ),
          isCurrent: () => mounted && active && currentRevision == revision,
          observeGrant: (grant, consent) {
            unawaited(publishedGrant?.cancel());
            publishedGrant = grant.snapshots().listen(
              (snapshot) {
                if (!mounted ||
                    !active ||
                    snapshot.metadata.isFromCache ||
                    FirebaseAuth.instance.currentUser?.uid != uid ||
                    currentRevision != revision) {
                  return;
                }
                final data = snapshot.data();
                final latest = data?['enabled'] == true
                    ? data!['consentRevision']
                    : null;
                if (latest == consent) return;
                setState(() {
                  revision++;
                  counts = {};
                });
                if (busy) {
                  refreshAfterGrantChange = true;
                } else {
                  unawaited(refresh());
                }
              },
              onError: (Object error) {
                if (!mounted || currentRevision != revision) return;
                setState(() {
                  revision++;
                  counts = {};
                  failed = true;
                });
                if (!busy) timer = Timer(const Duration(seconds: 15), start);
              },
            );
          },
        );
        if (!mounted ||
            currentRevision != revision ||
            FirebaseAuth.instance.currentUser?.uid != uid) {
          return;
        }
        counts = published;
      } else {
        counts = {};
      }
      if (mounted &&
          currentRevision == revision &&
          FirebaseAuth.instance.currentUser?.uid == uid) {
        setState(() {
          loadedUid = uid;
          failed = reportedFailure;
        });
      }
    } catch (_) {
      if (mounted && currentRevision == revision) {
        setState(() {
          failed = true;
          if (ref.read(applicationDeviceModeProvider).asData?.value ==
              ApplicationDeviceMode.caregiver) {
            counts = {};
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        timer?.cancel();
        if (refreshAfterGrantChange && active) {
          refreshAfterGrantChange = false;
          unawaited(refresh());
        } else if (active) {
          final patient =
              ref.read(applicationDeviceModeProvider).asData?.value ==
              ApplicationDeviceMode.patient;
          if (patient &&
              (enabled || pendingClosure || transferPending || failed)) {
            // Only SQLite status is refreshed while this page is visible.
            timer = Timer(
              const Duration(seconds: 15),
              () => unawaited(refresh()),
            );
          } else if (!patient && failed) {
            timer = Timer(const Duration(seconds: 15), start);
          }
        }
      }
    }
  }

  /// True once the server has confirmed the change.
  Future<bool> reconcileTypedConsent(String uid, bool enabled) async {
    final db = ref.read(databaseProvider);
    final config = ref.read(remoteDatabaseConfigProvider);
    final remote = ref.read(remoteDatabaseProvider(config));
    if (remote == null || !remote.canPublish) return false;
    final store = TypedFamilyMirrorStore(db);
    try {
      final scope = await store.readScope(uid, includeDisabled: !enabled);
      if (scope == null) return false;
      final conflict = await store.readConflictState(uid);
      if (conflict.remoteSourceId?.startsWith('restore:') == true ||
          (!enabled && !await store.hasPendingClosure(uid)))
        return false;
      final outcome = await remote.reconcileGrantOutcome(
        scope: scope,
        enabled: enabled,
        permitted: () => store.matchesConsent(scope, enabled: enabled),
      );
      switch (outcome.status) {
        case ReconcileGrantStatus.foreignSource:
          if (enabled) {
            await store.recordConflictState(
              ownerUid: uid,
              state: 'foreign_source',
              remoteSourceId: outcome.remoteSourceId,
            );
          } else {
            await store.settleRetiredClosure(scope);
          }
          if (mounted) await refresh();
        case ReconcileGrantStatus.superseded:
          if (enabled) {
            await store.recordConflictState(ownerUid: uid, state: 'superseded');
          } else {
            await store.settleRetiredClosure(scope);
          }
          if (mounted) await refresh();
        case ReconcileGrantStatus.reconciled:
          final familyId = outcome.familyId!;
          await store.clearConflictState(uid);
          if (enabled && !await store.bindPublicationFamily(scope, familyId)) {
            return false;
          }
          await store.confirmClosure(scope);
          if (enabled && !await usesTypedFamilyMirror(db) && mounted) {
            await remote.activateTypedMirror(
              store,
              uid: uid,
              stillEligible: () =>
                  mounted && FirebaseAuth.instance.currentUser?.uid == uid,
            );
          }
          await requestFamilyMirrorSync(db);
          if (mounted) await refresh();
          return true;
        case ReconcileGrantStatus.unavailable:
          break;
      }
    } on FirebaseException {
      // The next worker run retries the persisted consent.
    }
    return false;
  }

  Future<void> _transferCloudDataToThisPhone(String uid) async {
    if (busy || restoring || !mounted) return;
    final restoreUseCase = ref.read(restoreChildFromCloudUseCaseProvider);
    Future<bool> current() async =>
        mounted && FirebaseAuth.instance.currentUser?.uid == uid;
    late final RestoreChildFromCloudResult offer;
    late final int localCount;
    try {
      offer = await restoreUseCase.restoreIfRemoteSourceExists(
        childUid: uid,
        isCurrentAccount: current,
      );
      if (offer.sourceId == null) {
        await refresh();
        return;
      }
      localCount = offer.transferPending && !offer.intentPending
          ? 0
          : await restoreUseCase.countLocalUserRecords();
    } catch (_) {
      if (mounted) setState(() => failed = true);
      return;
    }
    if (!await current()) return;
    if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;
    if (!offer.transferPending &&
        localCount > 0 &&
        offer.remoteRecordCount == 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.lang.setupCloudEmptyCopy)));
      return;
    }
    if (!offer.transferPending || (offer.intentPending && localCount > 0)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(dialogContext.lang.familySyncReplaceLocalConfirmTitle),
          content: Text(
            (offer.remoteTransferInProgress
                    ? '${dialogContext.lang.setupCloudRemoteTransferInProgress}\n\n'
                    : '') +
                (offer.remoteRecordCount == null
                    ? ''
                    : '${dialogContext.lang.familySyncCountsAtLeast(offer.remoteRecordCount!)}\n\n') +
                (localCount > 0
                    ? '${dialogContext.lang.familySyncReplaceLocalConfirmBody(localCount)}\n\n${dialogContext.lang.setupCloudTransferConfirm}'
                    : dialogContext.lang.setupCloudTransferConfirm),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel,
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(dialogContext.lang.familySyncTransferToThisPhone),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        if (await current()) await refresh();
        return;
      }
    }
    if (!await current()) return;
    setState(() {
      restoring = true;
      failed = false;
    });
    try {
      if (offer.transferPending) {
        await restoreUseCase.resumePendingTransfer(
          childUid: uid,
          isCurrentAccount: current,
          allowReplaceLocalData: localCount > 0,
        );
      } else {
        await restoreUseCase.transferToThisPhone(
          childUid: uid,
          allowReplaceLocalData: localCount > 0,
          isCurrentAccount: current,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.familySyncRestoreSuccess)),
      );
      setState(() => restoring = false);
      await refresh(upload: true);
    } catch (error) {
      if (mounted) {
        if (error is PendingLocalRestoreOperations) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.lang.setupCloudPendingOperations)),
          );
        }
        setState(() {
          restoring = false;
          failed = true;
        });
        await refresh();
      }
    }
  }

  Future<void> _resetCloudCopy(String uid) async {
    if (busy || restoring || transferPending || !mounted) return;
    final useCase = ref.read(resetChildCloudMirrorUseCaseProvider);
    Future<bool> current() async =>
        mounted && FirebaseAuth.instance.currentUser?.uid == uid;
    try {
      final pending = await useCase.pendingRemoteSourceId(uid);
      final offer = pending == null
          ? await ref
                .read(restoreChildFromCloudUseCaseProvider)
                .restoreIfRemoteSourceExists(
                  childUid: uid,
                  isCurrentAccount: current,
                )
          : null;
      final source = pending ?? offer?.sourceId;
      if (source == null || !await current() || !mounted) return;
      if (offer?.remoteTransferInProgress == true ||
          offer?.transferPending == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              offer?.transferPending == true
                  ? context.lang.familySyncTransferPendingDescription
                  : context.lang.setupCloudRemoteTransferInProgress,
            ),
          ),
        );
        await refresh();
        return;
      }
      if (pending == null) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(context.lang.setupCloudReset),
            content: Text(context.lang.setupCloudResetConfirm),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.lang.setupCloudReset),
              ),
            ],
          ),
        );
        if (confirmed != true || !await current()) return;
      }
      setState(() {
        restoring = true;
        failed = false;
      });
      await useCase.reset(
        childUid: uid,
        expectedRemoteSourceId: source,
        confirmed: true,
        isCurrentAccount: current,
      );
      if (mounted) {
        setState(() => restoring = false);
        await refresh(upload: true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          restoring = false;
          failed = true;
        });
        await refresh();
      }
    }
  }

  Future<void> _dismissConflictAndDisable(String uid) async {
    if (busy || restoring || transferPending || !mounted) return;
    final db = ref.read(databaseProvider);
    final store = TypedFamilyMirrorStore(db);
    if (await ref
        .read(restoreChildFromCloudUseCaseProvider)
        .hasPendingLocalTransfer(uid))
      return;
    if ((await store.readConflictState(
          uid,
        )).remoteSourceId?.startsWith('restore:') ==
        true)
      return;
    await store.disableSharing(uid);
    await store.clearConflictState(uid);
    await requestFamilyMirrorSync(db, cancelPendingRun: true);
    if (mounted) {
      setState(() {
        enabled = false;
        conflictState = null;
      });
      await refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(googleAccountProvider, (_, next) {
      final uid = next.asData?.value?.uid;
      if (next.isLoading || uid == listeningUid) return;
      revision++;
      timer?.cancel();
      unawaited(signal?.cancel());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          loadedUid = null;
          counts = {};
        });
        listeningUid = uid;
        if (uid != null) start();
      });
    });
    final account = ref.watch(googleAccountProvider).asData?.value;
    final patient =
        ref.watch(applicationDeviceModeProvider).asData?.value ==
        ApplicationDeviceMode.patient;
    final familyStatus = patient && account != null
        ? ref.watch(secureFamilyStatusProvider(account.uid))
        : null;
    final mayDisable =
        (loadedUid == account?.uid &&
            (typedTransport || conflictState != null)) ||
        (familyStatus != null &&
            !familyStatus.isLoading &&
            !familyStatus.hasError &&
            familyStatus.asData?.value.members.isEmpty == true);
    final visible = loadedUid == account?.uid
        ? counts
        : <String, ({int records, int pending})>{};
    return Scaffold(
      appBar: AppBar(title: Text(context.lang.familySyncTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(context.lang.familySyncDescription),
            if (account == null)
              Text(context.lang.familyGoogleRequired)
            else ...[
              if (patient &&
                  loadedUid == account.uid &&
                  (transferPending ||
                      (enabled &&
                          conflictState == 'foreign_source' &&
                          !pendingReset)))
                Card(
                  key: const ValueKey('family-sync-foreign-source-card'),
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          transferPending
                              ? context.lang.familySyncTransferPendingTitle
                              : context.lang.familySyncForeignSourceTitle,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          transferPending
                              ? context
                                    .lang
                                    .familySyncTransferPendingDescription
                              : context.lang.familySyncForeignSourceDescription,
                        ),
                        if (restoring) ...[
                          const SizedBox(height: 12),
                          Text(context.lang.familySyncRestoringProgress),
                        ],
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              key: const ValueKey(
                                'family-sync-transfer-button',
                              ),
                              onPressed: busy || restoring
                                  ? null
                                  : () => _transferCloudDataToThisPhone(
                                      account.uid,
                                    ),
                              icon: const Icon(Icons.cloud_download_outlined),
                              label: Text(
                                transferPending
                                    ? context.lang.familySyncTransferResume
                                    : context
                                          .lang
                                          .familySyncTransferToThisPhone,
                              ),
                            ),
                            if (!transferPending)
                              OutlinedButton(
                                onPressed: busy || restoring
                                    ? null
                                    : () => _resetCloudCopy(account.uid),
                                child: Text(context.lang.setupCloudReset),
                              ),
                            if (!transferPending)
                              TextButton(
                                key: const ValueKey(
                                  'family-sync-not-now-button',
                                ),
                                onPressed: busy || restoring
                                    ? null
                                    : () => _dismissConflictAndDisable(
                                        account.uid,
                                      ),
                                child: Text(context.lang.familySyncNotNow),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              if (patient &&
                  loadedUid == account.uid &&
                  pendingReset &&
                  !transferPending)
                Card(
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.lang.setupCloudResetResume,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(context.lang.setupCloudResetFailed),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: busy || restoring
                              ? null
                              : () => _resetCloudCopy(account.uid),
                          icon: const Icon(Icons.restart_alt),
                          label: Text(context.lang.setupCloudResetResume),
                        ),
                      ],
                    ),
                  ),
                ),
              if (patient &&
                  loadedUid == account.uid &&
                  enabled &&
                  conflictState == 'superseded' &&
                  !transferPending)
                Card(
                  key: const ValueKey('family-sync-superseded-card'),
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.lang.familySyncSupersededTitle,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(context.lang.familySyncSupersededDescription),
                        const SizedBox(height: 12),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: OutlinedButton(
                            key: const ValueKey(
                              'family-sync-superseded-disable-button',
                            ),
                            onPressed: busy || restoring
                                ? null
                                : () => _dismissConflictAndDisable(account.uid),
                            child: Text(context.lang.familySyncDisableOnPhone),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (patient)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.lang.familySyncEnable),
                  subtitle: Text(
                    enabled && !mayDisable
                        ? context.lang.setupFamilyDisconnectBeforeDisable
                        : context.lang.familySyncOffline,
                  ),
                  value: enabled,
                  onChanged:
                      busy ||
                          restoring ||
                          transferPending ||
                          (enabled && !mayDisable)
                      ? null
                      : (value) async {
                          final currentAccount = ref
                              .read(googleAccountProvider)
                              .asData
                              ?.value;
                          if (currentAccount?.uid != account.uid ||
                              ref
                                      .read(applicationDeviceModeProvider)
                                      .asData
                                      ?.value !=
                                  ApplicationDeviceMode.patient) {
                            return;
                          }
                          if (value &&
                              !await ensureDataConsent(
                                context,
                                DataConsentScope.family,
                              )) {
                            return;
                          }
                          final db = ref.read(databaseProvider);
                          if (await ref
                              .read(restoreChildFromCloudUseCaseProvider)
                              .hasPendingLocalTransfer(account.uid))
                            return;
                          if ((await TypedFamilyMirrorStore(
                                    db,
                                  ).readConflictState(account.uid))
                                  .remoteSourceId
                                  ?.startsWith('restore:') ==
                              true)
                            return;
                          final typed =
                              value ||
                              conflictState != null ||
                              await usesTypedFamilyMirror(db);
                          if (!mounted ||
                              ref
                                      .read(googleAccountProvider)
                                      .asData
                                      ?.value
                                      ?.uid !=
                                  account.uid) {
                            return;
                          }
                          if (!typed) {
                            final roster = ref.read(
                              secureFamilyStatusProvider(account.uid),
                            );
                            if (roster.isLoading ||
                                roster.hasError ||
                                roster.asData?.value.members.isEmpty != true) {
                              return;
                            }
                          }
                          if (!value) {
                            await ref
                                .read(patientAppDatabaseProvider)
                                .cancelMirroringQueue();
                            if (!mounted ||
                                ref
                                        .read(googleAccountProvider)
                                        .asData
                                        ?.value
                                        ?.uid !=
                                    account.uid) {
                              return;
                            }
                          }
                          if (value) {
                            try {
                              await EnableInitialFamilySharing(db, () async {
                                final uid =
                                    FirebaseAuth.instance.currentUser?.uid;
                                return mounted && uid == account.uid
                                    ? uid
                                    : null;
                              })();
                            } on StateError {
                              if (mounted) setState(() => failed = true);
                              return;
                            }
                          } else {
                            final store = TypedFamilyMirrorStore(db);
                            await store.disableSharing(account.uid);
                            await store.clearConflictState(account.uid);
                            await requestFamilyMirrorSync(
                              db,
                              cancelPendingRun: true,
                            );
                          }
                          if (mounted) {
                            setState(() {
                              enabled = value;
                              if (!value) conflictState = null;
                            });
                          }
                          if (mounted && (value || typedTransport)) {
                            final confirmed = reconcileTypedConsent(
                              account.uid,
                              value,
                            );
                            // Shown only once the server has confirmed it.
                            unawaited(
                              confirmed.then((ok) {
                                if (ok && value && mounted) {
                                  FamilySharingEnabledDialog.show(context);
                                }
                              }),
                            );
                          }
                          await refresh(upload: value);
                        },
                ),
              if (loadedUid == account.uid)
                SoloBackupPanel(
                  key: ValueKey((
                    'solo-backup',
                    account.uid,
                    patient,
                    enabled,
                    pendingClosure,
                    transferPending,
                    pendingReset,
                    familyStatus?.asData?.value.members.length,
                  )),
                  uid: account.uid,
                  allowCreateAndRestore:
                      patient &&
                      !enabled &&
                      !pendingClosure &&
                      !transferPending &&
                      !pendingReset,
                ),
              if (patient &&
                  enabled &&
                  typedTransport &&
                  consentScope?.familyId != null &&
                  conflictState == null &&
                  !transferPending &&
                  !pendingReset &&
                  loadedUid == account.uid)
                FamilyStressConsentTile(
                  key: ValueKey((
                    'stress-consent',
                    account.uid,
                    consentScope?.familyId,
                    consentScope?.sourceId,
                    consentScope?.consentRevision,
                    consentScope?.deviceLease,
                  )),
                  uid: account.uid,
                ),
              if (patient &&
                  !enabled &&
                  pendingClosure &&
                  loadedUid == account.uid)
                Text(context.lang.familySyncClosurePending),
              if (busy || restoring) const LinearProgressIndicator(),
              if (failed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    context.lang.familySyncFailed,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => refresh(upload: patient && enabled),
                icon: const Icon(Icons.sync),
                label: Text(context.lang.familySyncNow),
              ),
              for (final integration in familyMirrorIntegrations)
                if (patient ||
                    integration.kind != 'stressEvents' ||
                    visible.containsKey('stressEvents'))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: !patient && integration.kind == 'stressEvents'
                        ? () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  FamilyStressHistoryPage(uid: account.uid),
                            ),
                          )
                        : null,
                    title: Text(
                      familySyncIntegrationLabel(context, integration.kind),
                    ),
                    subtitle: Text(
                      !patient &&
                              integration.kind == 'stressEvents' &&
                              (visible[integration.kind]?.records ?? 0) >= 200
                          ? context.lang.familySyncCountsAtLeast(200)
                          : context.lang.familySyncCounts(
                              visible[integration.kind]?.records ?? 0,
                              visible[integration.kind]?.pending ?? 0,
                            ),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}
