import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Processing that needs explicit consent for health data (GDPR art. 9(2)(a)).
enum DataConsentScope {
  /// Family sharing and the private cloud backup in Firebase.
  cloud,

  /// Sending meal, day or photo data to the selected AI provider.
  ai,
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

/// Keeps the consent record (text version and time) on this device, so the
/// app can show when consent was given and stop processing once withdrawn.
class DataConsentStore {
  DataConsentStore([Future<SharedPreferences> Function()? preferences])
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = DataConsentStore();

  final Future<SharedPreferences> Function() _preferences;

  static String _versionKey(DataConsentScope scope) =>
      'data_consent_${scope.name}_version';
  static String _timeKey(DataConsentScope scope) =>
      'data_consent_${scope.name}_granted_at';

  Future<DataConsentRecord?> read(DataConsentScope scope) async {
    final prefs = await _preferences();
    final version = prefs.getInt(_versionKey(scope));
    final millis = prefs.getInt(_timeKey(scope));
    if (version == null || millis == null) return null;
    return DataConsentRecord(
      version: version,
      grantedAt: DateTime.fromMillisecondsSinceEpoch(millis),
    );
  }

  Future<bool> has(DataConsentScope scope) async =>
      (await read(scope))?.isCurrent ?? false;

  Future<void> grant(DataConsentScope scope) async {
    final prefs = await _preferences();
    await prefs.setInt(_versionKey(scope), currentDataConsentVersion);
    await prefs.setInt(_timeKey(scope), clock.now().millisecondsSinceEpoch);
  }

  Future<void> revoke(DataConsentScope scope) async {
    final prefs = await _preferences();
    await prefs.remove(_versionKey(scope));
    await prefs.remove(_timeKey(scope));
  }
}

final dataConsentStoreProvider = Provider<DataConsentStore>(
  (ref) => DataConsentStore.instance,
);

/// Current consent record per scope; invalidate after granting or revoking.
final dataConsentProvider =
    FutureProvider.family<DataConsentRecord?, DataConsentScope>(
      (ref, scope) => ref.watch(dataConsentStoreProvider).read(scope),
    );
