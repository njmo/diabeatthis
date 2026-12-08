import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/identifiers/create_uuid.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import '../../family_chat/data/family_chat_guard_fence.dart';
import '../../family_chat/data/firestore_family_push_devices.dart';
import 'caregiver_glucose_fetcher.dart';
import 'glucose_apple_widget_registration.dart';
import 'glucose_activity_signal_registration.dart';
import 'glucose_activity_signal_lease.dart';
import 'glucose_glance_platform.dart';
import 'glucose_glance_runtime.dart';
import 'glucose_glance_scope.dart';
import 'glucose_signal_publisher.dart';

Future<void> _changes = Future.value();
Future<void> _serialize(Future<void> Function() operation) {
  final result = _changes.then((_) => operation());
  _changes = result.catchError((Object _) {});
  return result;
}

Future<void> setGlucoseSignalSharing(bool enabled) =>
    _serialize(() => _setGlucoseSignalSharing(enabled));

Future<void> _setGlucoseSignalSharing(bool enabled) async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw StateError('Account required');
  final prefs = await SharedPreferences.getInstance();
  if (!enabled) await prefs.setBool('glucose-share-revoke-pending-$uid', true);
  if (!enabled) await prefs.remove(glucoseSignalConsentKey(uid));
  final firestore = FirebaseFirestore.instance;
  final scope = await readGlanceMembership(firestore, uid);
  if (scope == null &&
      !enabled &&
      FirebaseAuth.instance.currentUser?.uid == uid) {
    await prefs.remove('glucose-share-revoke-pending-$uid');
    return;
  }
  if (scope?.role != 'child' || FirebaseAuth.instance.currentUser?.uid != uid) {
    throw StateError('Child account required');
  }
  final consent = firestore.doc(
    'families/${scope!.familyId}/glucoseConsent/current',
  );
  final previous =
      (await consent
              .get(const GetOptions(source: Source.server))
              .timeout(const Duration(seconds: 8)))
          .data();
  final revision = (previous?['revision'] as int? ?? 0) + 1;
  await consent
      .set({
        'enabled': enabled,
        'updatedAt': FieldValue.serverTimestamp(),
        'revision': revision,
        'epoch': scope.epoch,
      })
      .timeout(const Duration(seconds: 12));
  if (FirebaseAuth.instance.currentUser?.uid == uid) {
    if (enabled) {
      await prefs.setString(glucoseSignalConsentKey(uid), scope.epoch);
    }
    await prefs.remove('glucose-share-revoke-pending-$uid');
  }
}

Future<void> clearLocalGlucoseGlance() => _serialize(_clearLocalGlucoseGlance);

/// Auth notification may wait in the settings queue while a new login happens.
Future<void> clearLocalGlucoseGlanceIfSignedOut() => _serialize(() async {
  if (FirebaseAuth.instance.currentUser == null) {
    await _clearLocalGlucoseGlance();
  }
});

/// Reconcile an interrupted opt-in or restored preferences, under the same
/// foreground settings queue that can create a new generation.
Future<void> clearOrphanedAppleGlance() => _serialize(() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  if (prefs.getString(glucoseGlanceScopeKey) == null &&
      await const GlucoseGlancePlatform().available()) {
    await const GlucoseGlancePlatform().configure(null);
  }
});

Future<void> _clearLocalGlucoseGlance() async {
  if (kIsWeb) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final scope = prefs.getString(glucoseGlanceScopeKey);
  final owner = glucoseGlanceScopeOwner(scope);
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    // iOS local-only has no server push slot to revoke. Fence any old
    // in-flight publication before clearing the persisted opt-in.
    if (scope != null) {
      await const GlucoseGlancePlatform().clear(scope);
    } else if (await const GlucoseGlancePlatform().available()) {
      await const GlucoseGlancePlatform().configure(null);
    }
    await prefs.remove(glucoseGlanceScopeKey);
    try {
      await stopAppleActivitySignalLease();
    } finally {
      await disableAppleWidgetBackground(scope);
    }
    return;
  }
  if (owner != null) {
    await prefs.setBool('glucose-glance-revoke-pending-$owner', true);
  }
  await prefs.remove(glucoseGlanceScopeKey);
  if (defaultTargetPlatform == TargetPlatform.android) {
    try {
      await const GlucoseGlancePlatform().configure(null);
    } on MissingPluginException {
      /* Unit tests and non-native embedders. */
    }
  }
}

Future<void> setGlucoseGlanceEnabled(bool enabled) =>
    _serialize(() => _setGlucoseGlanceEnabled(enabled));

Future<void> refreshGlucoseRegistration() => _serialize(() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid != null &&
      prefs.getBool('glucose-glance-revoke-pending-$uid') == true) {
    await _setGlucoseGlanceEnabled(false);
  } else if (prefs.getString(glucoseGlanceScopeKey) != null) {
    await _setGlucoseGlanceEnabled(true, existingOnly: true);
  }
});

Future<void> _setGlucoseGlanceEnabled(
  bool enabled, {
  bool existingOnly = false,
}) async {
  if (kIsWeb) return;
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return _setAppleLocalGlanceEnabled(enabled, existingOnly: existingOnly);
  }
  if (defaultTargetPlatform != TargetPlatform.android) return;
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (!enabled) {
    await _clearLocalGlucoseGlance();
    if (uid != null) {
      final pendingPrefs = await SharedPreferences.getInstance();
      await pendingPrefs.setBool('glucose-glance-revoke-pending-$uid', true);
    }
  }
  if (uid == null) throw StateError('Account required');
  final firestore = FirebaseFirestore.instance;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final url = prefs.getString(nightscoutUrlKey) ?? '';
  final nsToken = prefs.getString(nightscoutTokenKey) ?? '';
  if (enabled) secureNightscoutBase(url);
  final member = enabled ? await readGlanceMembership(firestore, uid) : null;
  if (enabled &&
      (member?.role != 'managingCaregiver' ||
          !await glucoseSharingAllowed(firestore, member!.familyId))) {
    throw StateError('Consent and secure Nightscout connection required');
  }
  final binding = enabled
      ? encodeGlanceBinding(uid, member!.familyId, member.epoch, url, nsToken)
      : null;
  final oldScope = prefs.getString(glucoseGlanceScopeKey);
  if (existingOnly &&
      (oldScope == null || oldScope.split('|').first != binding)) {
    await _clearLocalGlucoseGlance();
    throw StateError('Subscription changed');
  }
  final token = enabled ? await FirebaseMessaging.instance.getToken() : null;
  if (enabled && token == null) throw StateError('Push token unavailable');
  final fence = SqliteChatGuardFence();
  var registrationAttempted = false;
  try {
    final sequence = await fence.nextRegistration();
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Account changed');
    }
    if (enabled) {
      // Durable intent makes an ambiguous timeout retryable as a revocation.
      await prefs.setBool('glucose-glance-revoke-pending-$uid', true);
    }
    registrationAttempted = true;
    final registered =
        await FirestoreFamilyPushDevices(
              firestore,
              () => FirebaseAuth.instance.currentUser?.uid,
            )
            .setRegistration(
              channel: FamilyPushChannel.glucose,
              uid: uid,
              installationId: sequence['installationId'] as String,
              counter: sequence['counter'] as int,
              token: token,
              enabled: enabled,
              familyId: member?.familyId,
              epoch: member?.epoch,
            )
            .timeout(const Duration(seconds: 12));
    if (enabled && !registered) throw StateError('Registration superseded');
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Account changed');
    }
    if (enabled) {
      await prefs.reload();
      final current = await readGlanceMembership(
        firestore,
        uid,
      ).timeout(const Duration(seconds: 8));
      if (FirebaseAuth.instance.currentUser?.uid != uid ||
          current != member ||
          current == null ||
          !await glucoseSharingAllowed(
            firestore,
            current.familyId,
          ).timeout(const Duration(seconds: 8))) {
        throw StateError('Consent changed');
      }
      await prefs.reload();
      if (FirebaseAuth.instance.currentUser?.uid != uid ||
          (prefs.getString(nightscoutUrlKey) ?? '') != url ||
          (prefs.getString(nightscoutTokenKey) ?? '') != nsToken ||
          (existingOnly &&
              prefs.getString(glucoseGlanceScopeKey) != oldScope)) {
        throw StateError('Connection changed');
      }
      final scope = existingOnly ? oldScope! : "$binding|${createUuid()}";
      await const GlucoseGlancePlatform().configure(scope);
      await prefs.setString(glucoseGlanceScopeKey, scope);
      await prefs.remove('glucose-glance-revoke-pending-$uid');
      await refreshGlucoseGlance();
    } else if (registered) {
      await prefs.remove('glucose-glance-revoke-pending-$uid');
    }
  } catch (_) {
    // Fail closed on ambiguous registration outcomes. Revoke the optional
    // channel on the next successful online lifecycle retry.
    if (enabled &&
        registrationAttempted &&
        FirebaseAuth.instance.currentUser?.uid == uid) {
      await _clearLocalGlucoseGlance();
    }
    rethrow;
  } finally {
    await fence.close();
  }
}

/// One explicit foreground action. Start only after a verified fresh read.
Future<void> startAppleGlucoseLiveActivity() => _serialize(() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final platform = const GlucoseGlancePlatform();
  AppleActivitySession? started;
  String? startedScope;
  await refreshGlucoseGlance(
    onPublished: (scope) async {
      started = await platform.startLiveActivity(scope);
      if (started != null) startedScope = scope;
    },
  );
  if (started == null) throw StateError('No authorized fresh reading');
  // Delivery is opportunistic; an unavailable FCM token must not prevent
  // the user's local Live Activity from starting.
  if (startedScope != null) {
    try {
      await startAppleActivitySignalLease(startedScope!, started!);
    } catch (_) {}
  }
});

Future<void> stopAppleGlucoseLiveActivity() => _serialize(() async {
  try {
    await const GlucoseGlancePlatform().stopLiveActivity();
  } finally {
    await stopAppleActivitySignalLease();
  }
});

/// Apple stage 1: strictly local presentation, no FCM registration, no
/// shared credentials, no automatic Live Activity or background refresh.
Future<void> _setAppleLocalGlanceEnabled(
  bool enabled, {
  required bool existingOnly,
}) async {
  if (!enabled) {
    await _clearLocalGlucoseGlance();
    return;
  }
  final platform = const GlucoseGlancePlatform();
  if (!await platform.available()) throw StateError('Widget unavailable');
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw StateError('Account required');
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final oldScope = prefs.getString(glucoseGlanceScopeKey);
  final url = prefs.getString(nightscoutUrlKey) ?? '';
  final token = prefs.getString(nightscoutTokenKey) ?? '';
  secureNightscoutBase(url);
  if (deviceModeFromPreferences(prefs) != ApplicationDeviceMode.caregiver ||
      !hasInitialConfiguration(prefs)) {
    throw StateError('Caregiver configuration required');
  }
  final firestore = FirebaseFirestore.instance;
  final member = await readGlanceMembership(
    firestore,
    uid,
  ).timeout(const Duration(seconds: 8));
  if (member == null ||
      member.role != 'managingCaregiver' ||
      !await glucoseSharingAllowed(
        firestore,
        member.familyId,
      ).timeout(const Duration(seconds: 8))) {
    throw StateError('Consent required');
  }
  final binding = encodeGlanceBinding(
    uid,
    member.familyId,
    member.epoch,
    url,
    token,
  );
  if (existingOnly &&
      (oldScope == null || oldScope.split('|').first != binding)) {
    await _clearLocalGlucoseGlance();
    throw StateError('Subscription changed');
  }
  await prefs.reload();
  if (FirebaseAuth.instance.currentUser?.uid != uid ||
      (prefs.getString(nightscoutUrlKey) ?? '') != url ||
      (prefs.getString(nightscoutTokenKey) ?? '') != token ||
      prefs.getString(glucoseGlanceScopeKey) != oldScope ||
      deviceModeFromPreferences(prefs) != ApplicationDeviceMode.caregiver ||
      !hasInitialConfiguration(prefs)) {
    throw StateError('Connection changed');
  }
  final scope = existingOnly ? oldScope! : "$binding|${createUuid()}";
  try {
    await platform.configure(scope);
    if (!await prefs.setString(glucoseGlanceScopeKey, scope)) {
      throw StateError('Could not persist opt-in');
    }
    await refreshGlucoseGlance();
  } catch (_) {
    await platform.clear(scope);
    await prefs.reload();
    if (prefs.getString(glucoseGlanceScopeKey) == scope) {
      await prefs.remove(glucoseGlanceScopeKey);
    }
    rethrow;
  }
}
