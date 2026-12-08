import 'package:cloud_firestore/cloud_firestore.dart';

import 'account_cloud_settings.dart';
import 'account_cloud_sync_settings.dart';

/// Explicit transfer of the signed-in account's safe preferences; no local
/// persistence or fallback to cached settings.
class AccountCloudSettingsRepository {
  const AccountCloudSettingsRepository(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;

  void _requireAccount(String uid) {
    if (uid.isEmpty || uid.contains('/') || currentUid() != uid) {
      throw StateError('Active account changed');
    }
  }

  DocumentReference<Map<String, dynamic>> _document(String uid) =>
      firestore.doc('users/$uid/settings/current');

  static void _requireConfirmed(DocumentSnapshot<Map<String, dynamic>> doc) {
    if (doc.metadata.isFromCache || doc.metadata.hasPendingWrites) {
      throw StateError('Account settings are not confirmed by the server');
    }
  }

  Future<AccountCloudSettings?> read({required String uid}) async {
    _requireAccount(uid);
    final snapshot = await _document(
      uid,
    ).get(const GetOptions(source: Source.server));
    _requireAccount(uid);
    _requireConfirmed(snapshot);
    if (!snapshot.exists) return null;
    final data = snapshot.data();
    if (data == null) {
      throw const FormatException('Missing account settings data');
    }
    return AccountCloudSettings.fromFirestore(data);
  }

  DocumentReference<Map<String, dynamic>> _syncDocument(String uid) =>
      firestore.doc('users/$uid/settings/synchronization');

  Future<AccountCloudSyncSettings?> readSynchronization({
    required String uid,
  }) async {
    _requireAccount(uid);
    final snapshot = await _syncDocument(
      uid,
    ).get(const GetOptions(source: Source.server));
    _requireAccount(uid);
    _requireConfirmed(snapshot);
    if (!snapshot.exists) return null;
    return AccountCloudSyncSettings.fromFirestore(
      snapshot.data() ??
          (throw const FormatException('Missing synchronization settings')),
    );
  }

  Future<void> updateSynchronization({
    required String uid,
    required AccountCloudSyncSettings defaults,
    required AccountCloudSyncSettings Function(AccountCloudSyncSettings) change,
    required Future<void> Function(Transaction) authorize,
  }) async {
    _requireAccount(uid);
    final document = _syncDocument(uid);
    await firestore.runTransaction((transaction) async {
      _requireAccount(uid);
      await authorize(transaction);
      final snapshot = await transaction.get(document);
      _requireAccount(uid);
      _requireConfirmed(snapshot);
      final existing = snapshot.exists
          ? AccountCloudSyncSettings.fromFirestore(
              snapshot.data() ??
                  (throw const FormatException(
                    'Missing synchronization settings',
                  )),
            )
          : defaults;
      final next = change(existing).toFirestore();
      // Avoid needless writes when the saved portable configuration is unchanged.
      if (snapshot.exists && _sameSettings(existing.toFirestore(), next))
        return;
      transaction.set(document, next);
    });
    _requireAccount(uid);
  }

  bool _sameSettings(Map<String, dynamic> a, Map<String, dynamic> b) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  /// An online-only transaction avoids leaving offline writes queued for a
  /// later account session. Replace the exact schema rather than merging keys.
  Future<void> write({
    required String uid,
    required AccountCloudSettings settings,
    required Future<void> Function(Transaction) authorize,
  }) async {
    _requireAccount(uid);
    final document = _document(uid);
    await firestore.runTransaction((transaction) async {
      _requireAccount(uid);
      await authorize(transaction);
      _requireAccount(uid);
      final snapshot = await transaction.get(document);
      _requireAccount(uid);
      _requireConfirmed(snapshot);
      if (snapshot.exists) {
        final existing = snapshot.data();
        if (existing == null) {
          throw const FormatException('Missing account settings data');
        }
        // An older client must not overwrite an unknown or damaged schema.
        AccountCloudSettings.fromFirestore(existing);
      }
      transaction.set(document, settings.toFirestore());
    });
    _requireAccount(uid);
  }

  /// Change only the explicit preference, preserving other server values.
  /// A missing document is initialized with the supplied local preferences.
  /// [authorize] may read membership and lease documents in the same transaction,
  /// ensuring a concurrent transfer causes the authorization to be retried.
  Future<void> updatePreference({
    required String uid,
    required AccountCloudSettings defaults,
    required AccountCloudSettings Function(AccountCloudSettings) change,
    required Future<void> Function(Transaction) authorize,
  }) async {
    _requireAccount(uid);
    final document = _document(uid);
    await firestore.runTransaction((transaction) async {
      _requireAccount(uid);
      await authorize(transaction);
      _requireAccount(uid);
      final snapshot = await transaction.get(document);
      _requireConfirmed(snapshot);
      final data = snapshot.data();
      final existing = snapshot.exists
          ? AccountCloudSettings.fromFirestore(
              data ??
                  (throw const FormatException(
                    'Missing account settings data',
                  )),
            )
          : defaults;
      _requireAccount(uid);
      transaction.set(document, change(existing).toFirestore());
    });
    _requireAccount(uid);
  }
}
