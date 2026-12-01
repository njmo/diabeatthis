import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../../core/data_sources/firestore/firestore_family_mirror_reader.dart';
import '../../../core/drift/family_sync/family_mirror_transport_mode.dart';
import '../../../core/drift/family_sync/typed_family_mirror_store.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../app_mode/application_device_mode.dart';
import '../../auth/google_authentication_providers.dart';
import '../../family/family_providers.dart';
import '../../l10n/language.dart';
import '../enable_initial_family_sharing.dart';
import '../family_mirror_integration.dart';
import '../remote_database_provider.dart';
import '../request_family_mirror_sync.dart';
import 'family_sync_labels.dart';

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
  bool enabled = false;
  bool typedTransport = false;
  bool pendingClosure = false;
  bool failed = false;
  bool active = true;
  int revision = 0;
  String? listeningUid;
  String? loadedUid;
  Map<String, ({int records, int pending})> counts = {};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => start());
  }

  void start() {
    if (!mounted || !active) return;
    timer?.cancel();
    unawaited(refresh());
    final uid = FirebaseAuth.instance.currentUser?.uid;
    listeningUid = uid;
    unawaited(signal?.cancel());
    unawaited(publishedGrant?.cancel());
    if (uid != null) {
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
        typedTransport = typed;
        pendingClosure = awaiting;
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
        } else if ((failed || pendingClosure) && active) {
          timer = Timer(const Duration(seconds: 15), start);
        }
      }
    }
  }

  Future<void> reconcileTypedConsent(String uid, bool enabled) async {
    final db = ref.read(databaseProvider);
    final config = ref.read(remoteDatabaseConfigProvider);
    final remote = ref.read(remoteDatabaseProvider(config));
    if (remote == null || !remote.canPublish) return;
    final store = TypedFamilyMirrorStore(db);
    try {
      final scope = await store.readScope(uid, includeDisabled: !enabled);
      if (scope == null) return;
      final familyId = await remote.reconcileGrant(
        scope: scope,
        enabled: enabled,
        permitted: () => store.matchesConsent(scope, enabled: enabled),
      );
      if (familyId != null) {
        if (enabled && !await store.bindPublicationFamily(scope, familyId)) {
          return;
        }
        await store.confirmClosure(scope);
        await requestFamilyMirrorSync(db);
        if (mounted) await refresh();
      }
    } on FirebaseException {
      // The next worker run retries the persisted consent.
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
        (loadedUid == account?.uid && typedTransport) ||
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
                  onChanged: busy || (enabled && !mayDisable)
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
                          final db = ref.read(databaseProvider);
                          final typed =
                              value || await usesTypedFamilyMirror(db);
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
                            await TypedFamilyMirrorStore(
                              db,
                            ).disableSharing(account.uid);
                            await requestFamilyMirrorSync(
                              db,
                              cancelPendingRun: true,
                            );
                          }
                          if (mounted) setState(() => enabled = value);
                          if (mounted && typedTransport) {
                            unawaited(
                              reconcileTypedConsent(account.uid, value),
                            );
                          }
                          await refresh(upload: value);
                        },
                ),
              if (patient &&
                  !enabled &&
                  pendingClosure &&
                  loadedUid == account.uid)
                Text(context.lang.familySyncClosurePending),
              if (busy) const LinearProgressIndicator(),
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
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    familySyncIntegrationLabel(context, integration.kind),
                  ),
                  subtitle: Text(
                    context.lang.familySyncCounts(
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
