import 'dart:async';

import 'package:clock/clock.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/google_authentication_providers.dart';

/// Purposes that each need their own explicit consent (GDPR art. 7, 9(2)(a)).
enum DataConsentScope {
  /// Sharing health data with approved family members through Firebase.
  family,

  /// The private cloud backup in Firebase, visible only to the account.
  backup,

  /// Sending meal, day or photo data to the selected AI provider.
  ai,

  /// Sending ingredient names and brands to the AI provider to pick icons.
  icons,
}

/// Bump when the consent text changes materially: older consents stop counting
/// and the user is asked again.
const currentDataConsentVersion = 1;

class DataConsentRecord {
  const DataConsentRecord({required this.version, required this.grantedAt});
  final int version;
  final DateTime grantedAt;
  bool get isCurrent => version >= currentDataConsentVersion;
}

/// What was confirmed and when, including a withdrawal, for the account record.
class ConsentHistory {
  const ConsentHistory({
    required this.version,
    required this.grantedAt,
    this.withdrawnAt,
  });
  final int version;
  final DateTime grantedAt;
  final DateTime? withdrawnAt;

  String get fingerprint =>
      '$version:${grantedAt.millisecondsSinceEpoch}:'
      '${withdrawnAt?.millisecondsSinceEpoch ?? ''}';
}

/// Fires after any confirmation is given or withdrawn on this device, so it
/// can be copied to the account.
final consentRecordChanges = StreamController<void>.broadcast();

/// Keeps consent records (text version, date and time) on this device, per
/// signed-in account ("local" without one), so the app can show when consent
/// was given and stop processing once withdrawn.
class DataConsentStore {
  DataConsentStore([
    Future<SharedPreferences> Function()? preferences,
    String Function()? currentSubject,
  ]) : _preferences = preferences ?? SharedPreferences.getInstance,
       _currentSubject = currentSubject ?? signedInConsentSubject;

  static final instance = DataConsentStore();

  final Future<SharedPreferences> Function() _preferences;
  final String Function() _currentSubject;

  static String _versionKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_version';
  static String _timeKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_granted_at';
  static String _withdrawnKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_withdrawn_at';
  static String _lastVersionKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_last_version';

  static void _saved(bool ok) {
    if (!ok) throw StateError('Consent record could not be saved');
  }

  /// [subject] defaults to the signed-in account. [fresh] rereads storage, for
  /// isolates that may have missed a change made on another one.
  Future<DataConsentRecord?> read(
    DataConsentScope scope, {
    String? subject,
    bool fresh = false,
  }) async {
    final prefs = await _preferences();
    if (fresh) await prefs.reload();
    final who = subject ?? _currentSubject();
    final version = prefs.getInt(_versionKey(scope, who));
    final millis = prefs.getInt(_timeKey(scope, who));
    if (version == null || millis == null) return null;
    return DataConsentRecord(
      version: version,
      grantedAt: DateTime.fromMillisecondsSinceEpoch(millis),
    );
  }

  Future<bool> has(
    DataConsentScope scope, {
    String? subject,
    bool fresh = false,
  }) async =>
      (await read(scope, subject: subject, fresh: fresh))?.isCurrent ?? false;

  /// The last consent given for [subject], also after it was withdrawn.
  Future<ConsentHistory?> history(
    DataConsentScope scope, {
    required String subject,
  }) async {
    final prefs = await _preferences();
    final granted = prefs.getInt(_timeKey(scope, subject));
    final version =
        prefs.getInt(_versionKey(scope, subject)) ??
        prefs.getInt(_lastVersionKey(scope, subject));
    if (granted == null || version == null) return null;
    final withdrawn = prefs.getInt(_withdrawnKey(scope, subject));
    return ConsentHistory(
      version: version,
      grantedAt: DateTime.fromMillisecondsSinceEpoch(granted),
      withdrawnAt: withdrawn == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(withdrawn),
    );
  }

  Future<void> grant(DataConsentScope scope) async {
    final prefs = await _preferences();
    final who = _currentSubject();
    _saved(
      await prefs.setInt(
        _timeKey(scope, who),
        clock.now().millisecondsSinceEpoch,
      ),
    );
    _saved(
      await prefs.setInt(_versionKey(scope, who), currentDataConsentVersion),
    );
    await prefs.setInt(_lastVersionKey(scope, who), currentDataConsentVersion);
    await prefs.remove(_withdrawnKey(scope, who));
    consentRecordChanges.add(null);
  }

  /// Withdrawal keeps when consent was given and adds when it was withdrawn.
  Future<void> revoke(DataConsentScope scope) async {
    final prefs = await _preferences();
    final who = _currentSubject();
    _saved(await prefs.remove(_versionKey(scope, who)));
    await prefs.setInt(
      _withdrawnKey(scope, who),
      clock.now().millisecondsSinceEpoch,
    );
    consentRecordChanges.add(null);
  }
}

/// The signed-in Firebase account, or "local" when there is none.
String signedInConsentSubject() {
  try {
    if (Firebase.apps.isEmpty) return localConsentSubject;
    return FirebaseAuth.instance.currentUser?.uid ?? localConsentSubject;
  } catch (_) {
    return localConsentSubject;
  }
}

const localConsentSubject = 'local';

final dataConsentStoreProvider = Provider<DataConsentStore>(
  (ref) => DataConsentStore.instance,
);

/// Current consent record per scope; invalidate after granting or revoking.
final dataConsentProvider =
    FutureProvider.family<DataConsentRecord?, DataConsentScope>((ref, scope) {
      // Rebuilt for the account now signed in.
      ref.watch(googleAccountProvider);
      return ref.watch(dataConsentStoreProvider).read(scope);
    });
