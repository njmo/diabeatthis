import 'dart:async';

import 'package:clock/clock.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/google_authentication_providers.dart';
import 'consent_events.dart';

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
}

/// Fires after any confirmation is given or withdrawn on this device, so it
/// can be copied to the account.
final consentRecordChanges = StreamController<void>.broadcast();

/// Counts confirmation changes, so screens showing them rebuild.
final consentRevisionProvider = StreamProvider<int>((ref) async* {
  var revision = 0;
  yield revision;
  await for (final _ in consentRecordChanges.stream) {
    yield ++revision;
  }
});

/// Keeps consent records (text version, date and time) on this device, per
/// signed-in account ("local" without one), so the app can show when consent
/// was given and stop processing once withdrawn.
class DataConsentStore {
  DataConsentStore([
    Future<SharedPreferences> Function()? preferences,
    String Function()? currentSubject,
  ]) : _preferences = preferences ?? SharedPreferences.getInstance,
       _currentSubject = currentSubject ?? signedInConsentSubject,
       events = ConsentEventLog(preferences);

  static final instance = DataConsentStore();

  final Future<SharedPreferences> Function() _preferences;
  final String Function() _currentSubject;

  /// Every grant and withdrawal, per account.
  final ConsentEventLog events;

  /// The account a decision is recorded for; take it before asking.
  String get currentSubject => _currentSubject();

  static String _versionKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_version';
  static String _timeKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_granted_at';
  static String _withdrawnKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_withdrawn_at';
  static String _lastVersionKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_last_version';

  static String _currentKey(DataConsentScope scope, String subject) =>
      'data_consent_${scope.name}_${subject}_current_event';

  Future<void>? _updates;

  Future<T> _update<T>(Future<T> Function() action) {
    final result = _updates?.then((_) => action()) ?? action();
    late final Future<void> pending;
    pending = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_updates, pending)) _updates = null;
        });
    _updates = pending;
    return result;
  }

  ConsentEvent? _legacyGrant(
    SharedPreferences prefs,
    DataConsentScope scope,
    String subject,
  ) {
    final version =
        prefs.getInt(_versionKey(scope, subject)) ??
        prefs.getInt(_lastVersionKey(scope, subject));
    final granted = prefs.getInt(_timeKey(scope, subject));
    if (version == null || granted == null) return null;
    return ConsentEvent(
      kind: scope.name,
      action: ConsentAction.granted,
      version: version,
      at: DateTime.fromMillisecondsSinceEpoch(granted),
    );
  }

  ConsentEvent? _current(
    SharedPreferences prefs,
    DataConsentScope scope,
    String subject,
  ) {
    final saved = prefs.getString(_currentKey(scope, subject));
    final event = saved == null ? null : ConsentEvent.decode(saved);
    if (event != null) return event;
    final grant = _legacyGrant(prefs, scope, subject);
    final activeVersion = prefs.getInt(_versionKey(scope, subject));
    final withdrawn = prefs.getInt(_withdrawnKey(scope, subject));
    if (withdrawn != null &&
        (activeVersion == null ||
            grant == null ||
            withdrawn >= grant.at.millisecondsSinceEpoch)) {
      return ConsentEvent(
        kind: scope.name,
        action: ConsentAction.withdrawn,
        version: grant?.version ?? currentDataConsentVersion,
        at: DateTime.fromMillisecondsSinceEpoch(withdrawn),
      );
    }
    return activeVersion == null ? null : grant;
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
    final event = _current(prefs, scope, subject ?? _currentSubject());
    if (event == null || event.action == ConsentAction.withdrawn) return null;
    return DataConsentRecord(version: event.version, grantedAt: event.at);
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
    final current = _current(prefs, scope, subject);
    if (current == null) return null;
    if (current.action == ConsentAction.granted) {
      return ConsentHistory(version: current.version, grantedAt: current.at);
    }
    final history = await events.read(subject);
    final granted =
        latestConsentEvent([
          for (final event in history)
            if (event.action == ConsentAction.granted &&
                event.compareTo(current) < 0)
              event,
        ], scope.name) ??
        _legacyGrant(prefs, scope, subject);
    if (granted == null) return null;
    return ConsentHistory(
      version: granted.version,
      grantedAt: granted.at,
      withdrawnAt: current.at,
    );
  }

  Future<void> grant(DataConsentScope scope, {String? subject}) =>
      _record(scope, subject ?? _currentSubject(), ConsentAction.granted);

  Future<void> revoke(DataConsentScope scope, {String? subject}) =>
      _record(scope, subject ?? _currentSubject(), ConsentAction.withdrawn);

  Future<void> _record(
    DataConsentScope scope,
    String subject,
    ConsentAction action,
  ) => _update(() async {
    final prefs = await _preferences();
    final current = _current(prefs, scope, subject);
    final known = latestConsentEvent(await events.read(subject), scope.name);
    final last =
        known != null && (current == null || known.compareTo(current) > 0)
        ? known
        : current;
    final event = ConsentEvent(
      kind: scope.name,
      action: action,
      version: action == ConsentAction.granted
          ? currentDataConsentVersion
          : last?.version ?? currentDataConsentVersion,
      at: clock.now(),
      revision: (last?.revision ?? 0) + 1,
    );
    await events.add(subject, event);
    await _saveCurrent(prefs, scope, subject, event);
    consentRecordChanges.add(null);
  });

  Future<void> _saveCurrent(
    SharedPreferences prefs,
    DataConsentScope scope,
    String subject,
    ConsentEvent event,
  ) async {
    if (!await prefs.setString(_currentKey(scope, subject), event.encode())) {
      throw StateError('Consent record could not be saved');
    }
  }

  Future<bool> isWithdrawn(DataConsentScope scope, String subject) async =>
      _current(await _preferences(), scope, subject)?.action ==
      ConsentAction.withdrawn;

  /// Applies the newest known decision for each purpose.
  Future<bool> applyHistory(String subject) => _update(() async {
    final history = await events.read(subject);
    final prefs = await _preferences();
    var changed = false;
    for (final scope in DataConsentScope.values) {
      final latest = latestConsentEvent(history, scope.name);
      if (latest == null) continue;
      final current = _current(prefs, scope, subject);
      if (current != null) {
        if (latest.compareTo(current) <= 0) continue;
        // A withdrawal which only exists in old local storage may never
        // have been seen by the device supplying the grant.
        if (current.revision == 0 &&
            current.action == ConsentAction.withdrawn &&
            latest.action == ConsentAction.granted) {
          final previousGrant = _legacyGrant(prefs, scope, subject);
          final alreadyWithdrawn =
              latest.revision == 0 &&
              previousGrant != null &&
              !latest.at.isAfter(previousGrant.at);
          final olderUnrelatedGrant =
              !latest.at.isAfter(current.at) &&
              !history.any((event) => event.id == current.id);
          if (alreadyWithdrawn || olderUnrelatedGrant) continue;
        }
      }
      await _saveCurrent(prefs, scope, subject, latest);
      changed = true;
    }
    return changed;
  });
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
      // Rebuilt for the account now signed in and after any change.
      ref.watch(googleAccountProvider);
      ref.watch(consentRevisionProvider);
      return ref.watch(dataConsentStoreProvider).read(scope);
    });
