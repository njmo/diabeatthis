import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../l10n/language.dart';
import '../../auth/google_authentication_providers.dart';
import '../family_stress_consent.dart';

/// Explicit, server-confirmed view. The app never serves cached history or
/// persists rows to its local database; Firestore SDK may retain its own cache.
/// All scope watchers are cancelled when leaving the page.
class FamilyStressHistoryPage extends ConsumerStatefulWidget {
  const FamilyStressHistoryPage({super.key, required this.uid});
  final String uid;
  @override
  ConsumerState<FamilyStressHistoryPage> createState() =>
      _FamilyStressHistoryPageState();
}

class _FamilyStressHistoryPageState
    extends ConsumerState<FamilyStressHistoryPage>
    with WidgetsBindingObserver {
  final subscriptions = <StreamSubscription>[];
  List<Map<String, dynamic>>? rows;
  bool loading = true;
  bool failed = false;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(load);
  }

  void invalidate() {
    generation++;
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    subscriptions.clear();
    if (mounted)
      setState(() {
        rows = null;
        loading = false;
        failed = true;
      });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(load());
    } else {
      invalidate();
    }
  }

  @override
  void dispose() {
    generation++;
    WidgetsBinding.instance.removeObserver(this);
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  Future<void> load() async {
    invalidate();
    if (!mounted) return;
    final current = ++generation;
    setState(() {
      failed = false;
      loading = true;
    });
    try {
      final service = ref.read(familyStressConsentProvider);
      final consent = await service?.read(widget.uid);
      if (consent == null || !consent.enabled || service == null)
        throw StateError('Consent unavailable');
      if (!mounted || generation != current) return;
      final firestore = service.firestore;
      final signal = familyMirrorSource(firestore, consent.familyId);
      final grant = familyPublicationGrant(
        firestore,
        consent.familyId,
        consent.sourceId,
      );
      final category = firestore.doc(
        'families/${consent.familyId}/mirror/stressConsent',
      );
      const server = GetOptions(source: Source.server);
      final grantDoc = await grant.get(server);
      final revision = grantDoc.data()?['consentRevision'];
      if (grantDoc.metadata.isFromCache ||
          grantDoc.metadata.hasPendingWrites ||
          grantDoc.data()?['enabled'] != true ||
          revision is! int)
        throw StateError('Scope unavailable');
      bool valid() =>
          mounted &&
          generation == current &&
          service.currentUid() == widget.uid;
      if (!valid()) return;
      void watch(
        DocumentReference<Map<String, dynamic>> document,
        bool Function(Map<String, dynamic>?) matches,
      ) {
        subscriptions.add(
          document
              .snapshots(includeMetadataChanges: true)
              .listen(
                (event) {
                  if (!valid()) return;
                  if (event.metadata.isFromCache ||
                      event.metadata.hasPendingWrites) {
                    if (rows != null) invalidate();
                    return;
                  }
                  if (!matches(event.data())) invalidate();
                },
                onError: (Object _) {
                  if (valid()) invalidate();
                },
              ),
        );
      }

      watch(
        signal,
        (data) =>
            data?['sourceId'] == consent.sourceId &&
            data?['ownerUid'] == consent.ownerUid,
      );
      watch(
        grant,
        (data) =>
            data?['enabled'] == true &&
            data?['consentRevision'] == revision &&
            (data?['phase'] ?? 'active') == 'active',
      );
      watch(
        category,
        (data) =>
            data?['ownerUid'] == consent.ownerUid &&
            data?['sourceId'] == consent.sourceId &&
            data?['consentRevision'] == revision &&
            data?['enabled'] == true,
      );
      final member = firestore.doc('users/${widget.uid}/family/current');
      watch(
        member,
        (data) =>
            data?['familyId'] == consent.familyId &&
            ['caregiver', 'managingCaregiver'].contains(data?['role']),
      );
      final base = familyEntries(firestore, consent.familyId, 'stressEvents')
          .where('kind', isEqualTo: 'stressEvents')
          .where('sourceId', isEqualTo: consent.sourceId)
          .where('consentRevision', isEqualTo: revision)
          .where('deleted', isEqualTo: false)
          .orderBy(FieldPath.documentId)
          .limit(200);
      final result = <Map<String, dynamic>>[];
      QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
      while (valid()) {
        final page =
            await (cursor == null ? base : base.startAfterDocument(cursor)).get(
              server,
            );
        if (page.metadata.isFromCache || page.metadata.hasPendingWrites)
          throw StateError('History unavailable');
        for (final doc in page.docs) {
          final data = doc.data()['payload'];
          if (data is Map<String, dynamic>) result.add(data);
        }
        if (page.size < 200) break;
        cursor = page.docs.last;
      }
      final finalConsent = await service.read(widget.uid);
      if (!valid() ||
          finalConsent?.enabled != true ||
          finalConsent?.sourceId != consent.sourceId)
        throw StateError('Consent changed');
      result.sort(
        (a, b) => ((b['occurred_at'] as int?) ?? 0).compareTo(
          (a['occurred_at'] as int?) ?? 0,
        ),
      );
      if (valid())
        setState(() {
          rows = result;
          loading = false;
        });
    } catch (_) {
      if (mounted && generation == current) invalidate();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(googleAccountProvider, (_, next) {
      if (next.asData?.value?.uid != widget.uid) invalidate();
    });
    return Scaffold(
      appBar: AppBar(title: Text(context.lang.familyStressShareTitle)),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : failed || rows == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(context.lang.familySyncFailed),
                  TextButton(
                    onPressed: load,
                    child: Text(context.lang.commonRetry),
                  ),
                ],
              ),
            )
          : ListView.builder(
              itemCount: rows!.length,
              itemBuilder: (context, index) {
                final row = rows![index];
                final timestamp = row['occurred_at'];
                final label = switch (row['stress_level']) {
                  'low' => context.lang.familyStressLow,
                  'moderate' => context.lang.familyStressModerate,
                  'high' => context.lang.familyStressHigh,
                  _ => '—',
                };
                final date = timestamp is int
                    ? DateTime.fromMillisecondsSinceEpoch(timestamp)
                    : null;
                final notes = row['notes'];
                return ListTile(
                  title: Text(label),
                  subtitle: Text(
                    [
                      if (date != null)
                        MaterialLocalizations.of(
                          context,
                        ).formatMediumDate(date),
                      if (notes is String && notes.isNotEmpty) notes,
                    ].join('\n'),
                  ),
                );
              },
            ),
    );
  }
}
