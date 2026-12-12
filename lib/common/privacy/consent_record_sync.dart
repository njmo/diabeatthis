import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/drift/providers/database_provider.dart';
import '../../core/logger/logger.dart';
import '../auth/google_authentication_providers.dart';
import 'consent_events.dart';
import 'data_consent.dart';
import 'medical_disclaimer_gate.dart';
import 'withdraw_family_consent.dart';

/// One confirmation or withdrawal as stored on the account. The client may
/// add events but never change or delete them.
Map<String, Object?> consentEventDocument(ConsentEvent event) => {
  'schemaVersion': 1,
  'kind': event.kind,
  'action': event.action.name,
  'version': event.version,
  'at': Timestamp.fromDate(event.at),
  if (event.revision > 0) 'revision': event.revision,
  'recordedAt': FieldValue.serverTimestamp(),
};

ConsentEvent? consentEventFromDocument(Map<String, dynamic> data) {
  final kind = data['kind'];
  final action = ConsentAction.values.asNameMap()[data['action']];
  final version = data['version'];
  final at = data['at'];
  final revision = data['revision'] ?? 0;
  if (kind is! String ||
      !consentEventKinds.contains(kind) ||
      action == null ||
      version is! int ||
      revision is! int ||
      revision < 0 ||
      at is! Timestamp) {
    return null;
  }
  return ConsentEvent(
    kind: kind,
    action: action,
    version: version,
    at: at.toDate(),
    revision: revision,
  );
}

/// Keeps the account's confirmation history the same on every phone: uploads
/// events recorded here, then takes over those recorded elsewhere, so a
/// withdrawal on one phone also stops processing on the others.
class ConsentRecordSync {
  ConsentRecordSync({
    required this.firestore,
    required this.uid,
    required this.currentUid,
    this.onFamilyWithdrawn,
    DataConsentStore? store,
    Future<SharedPreferences> Function()? preferences,
    Future<bool> Function(String uid)? applyMedicalNotice,
  }) : store = store ?? DataConsentStore.instance,
       _preferences = preferences ?? SharedPreferences.getInstance,
       _applyMedicalNotice = applyMedicalNotice ?? applyMedicalNoticeHistory;

  final FirebaseFirestore firestore;
  final String uid;
  final String? Function() currentUid;
  final Future<void> Function()? onFamilyWithdrawn;
  final DataConsentStore store;
  final Future<SharedPreferences> Function() _preferences;
  final Future<bool> Function(String uid) _applyMedicalNotice;
  Future<void>? _running;
  bool _again = false;

  String get _syncedKey => 'consent_events_synced_$uid';
  static const _networkTimeout = Duration(seconds: 15);

  /// Runs one pass at a time; a change during a pass runs another.
  Future<void> sync() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = () async {
      try {
        do {
          _again = false;
          await _syncOnce();
        } while (_again);
      } finally {
        _running = null;
      }
    }();
  }

  Future<void> _syncOnce() async {
    if (currentUid() != uid) return;
    try {
      await _applyHistory();
    } finally {
      await _syncEvents();
    }
  }

  Future<void> _stopSharingIfWithdrawn() async {
    if (currentUid() == uid &&
        await store.isWithdrawn(DataConsentScope.family, uid) &&
        currentUid() == uid) {
      await onFamilyWithdrawn?.call();
    }
  }

  Future<void> _syncEvents() async {
    if (currentUid() != uid) return;
    final prefs = await _preferences();
    final synced = {...?prefs.getStringList(_syncedKey)};
    final collection = firestore.collection('users/$uid/consentEvents');
    for (final event in await store.events.read(uid)) {
      if (synced.contains(event.id)) continue;
      if (currentUid() != uid) return;
      await collection
          .doc(event.id)
          .set(consentEventDocument(event))
          .timeout(_networkTimeout);
      synced.add(event.id);
      await prefs.setStringList(_syncedKey, synced.toList());
    }

    final remote = await collection.get().timeout(_networkTimeout);
    if (currentUid() != uid) return;
    final events = [
      for (final doc in remote.docs) ?consentEventFromDocument(doc.data()),
    ];
    final added = await store.events.merge(uid, events);
    if (added.isNotEmpty) {
      synced.addAll(added.map((event) => event.id));
      await prefs.setStringList(_syncedKey, synced.toList());
      await _applyHistory();
    }
  }

  Future<void> _applyHistory() async {
    if (currentUid() != uid) return;
    if (await store.applyHistory(uid)) consentRecordChanges.add(null);
    await _stopSharingIfWithdrawn();
    if (currentUid() == uid && await _applyMedicalNotice(uid)) {
      consentRecordChanges.add(null);
    }
  }
}

/// Watched by the app: syncs confirmations after sign-in, after changes and
/// every half hour while the app runs.
final consentRecordSyncProvider = Provider<void>((ref) {
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final firestore = ref.watch(firestoreProvider);
  if (uid == null || firestore == null) return;
  final sync = ConsentRecordSync(
    firestore: firestore,
    uid: uid,
    currentUid: () => FirebaseAuth.instance.currentUser?.uid,
    onFamilyWithdrawn: () async {
      if (!ref.mounted) return;
      await stopFamilySharingFor(
        ref.read(databaseProvider),
        ref.read(patientAppDatabaseProvider),
        uid,
      );
    },
  );
  Future<void> run() async {
    try {
      await sync.sync();
    } catch (error) {
      Log.w('Privacy', 'Could not sync consent records: $error');
    }
  }

  unawaited(run());
  final subscription = consentRecordChanges.stream.listen((_) => run());
  final timer = Timer.periodic(const Duration(minutes: 30), (_) => run());
  ref.onDispose(() {
    subscription.cancel();
    timer.cancel();
  });
});
