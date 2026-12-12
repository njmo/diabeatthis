import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/logger/logger.dart';
import '../auth/google_authentication_providers.dart';
import 'data_consent.dart';
import 'medical_disclaimer_gate.dart';

/// Document names under users/{uid}/consents, one per confirmation.
const consentRecordKinds = ['family', 'backup', 'ai', 'icons', 'medicalNotice'];

/// One confirmation as stored on the account: what version of the text was
/// confirmed, the date and time on the phone, any withdrawal, and the server
/// time it was recorded.
Map<String, Object?> consentRecordDocument(ConsentHistory history) => {
  'schemaVersion': 1,
  'version': history.version,
  'grantedAt': Timestamp.fromDate(history.grantedAt),
  'withdrawnAt': history.withdrawnAt == null
      ? null
      : Timestamp.fromDate(history.withdrawnAt!),
  'recordedAt': FieldValue.serverTimestamp(),
};

/// Copies the signed-in account's confirmations to Firebase, so they survive
/// reinstalling the app and can be shown on request. The phone keeps its own
/// copy; a failed upload is retried at the next launch or change.
class ConsentRecordSync {
  ConsentRecordSync({
    required this.firestore,
    required this.uid,
    required this.currentUid,
    DataConsentStore? store,
    Future<SharedPreferences> Function()? preferences,
  }) : store = store ?? DataConsentStore.instance,
       _preferences = preferences ?? SharedPreferences.getInstance;

  final FirebaseFirestore firestore;
  final String uid;
  final String? Function() currentUid;
  final DataConsentStore store;
  final Future<SharedPreferences> Function() _preferences;
  Future<void>? _running;
  bool _again = false;

  static String _syncedKey(String uid, String kind) =>
      'consent_record_synced_${uid}_$kind';

  Future<ConsentHistory?> _history(String kind) => kind == 'medicalNotice'
      ? medicalNoticeHistory(uid)
      : store.history(DataConsentScope.values.byName(kind), subject: uid);

  /// Runs one upload at a time; a change during an upload runs another.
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
    final prefs = await _preferences();
    for (final kind in consentRecordKinds) {
      if (currentUid() != uid) return;
      final history = await _history(kind);
      if (history == null) continue;
      if (prefs.getString(_syncedKey(uid, kind)) == history.fingerprint) {
        continue;
      }
      await firestore
          .doc('users/$uid/consents/$kind')
          .set(consentRecordDocument(history));
      await prefs.setString(_syncedKey(uid, kind), history.fingerprint);
    }
  }
}

/// Watched by the app: uploads confirmations after sign-in and after changes.
final consentRecordSyncProvider = Provider<void>((ref) {
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final firestore = ref.watch(firestoreProvider);
  if (uid == null || firestore == null) return;
  final sync = ConsentRecordSync(
    firestore: firestore,
    uid: uid,
    currentUid: () => FirebaseAuth.instance.currentUser?.uid,
  );
  Future<void> run() async {
    try {
      await sync.sync();
    } catch (error) {
      Log.w('Privacy', 'Could not record consents on the account: $error');
    }
  }

  unawaited(run());
  final subscription = consentRecordChanges.stream.listen((_) => run());
  ref.onDispose(subscription.cancel);
});
