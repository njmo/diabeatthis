import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import '../../family_chat/data/family_chat_guard_fence.dart';
import '../../family_chat/data/firestore_family_push_devices.dart';
import 'glucose_activity_signal_lease.dart';
import 'glucose_glance_platform.dart';
import 'glucose_glance_runtime.dart';
import 'glucose_glance_scope.dart';

String _pending(String uid) => 'glucose-activity-signal-revoke-$uid';
const _registeredKey = 'glucose-activity-signal-registered';
Future<void> _queue = Future.value();
Future<void> _serial(Future<void> Function() action) {
  final next = _queue.then((_) => action());
  _queue = next.catchError((Object _) {});
  return next;
}

bool get _supported =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.iOS &&
    appleLiveActivitySignalClientEnabled;

/// An explicit activity start grants only an eight-hour signal lease.
/// No persistent FCM registration for an inactive or force-ended Live Activity.
Future<void> startAppleActivitySignalLease(
  String scope,
  AppleActivitySession session,
) => _serial(() async {
  if (!_supported) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null ||
      glucoseGlanceScopeOwner(scope) != uid ||
      prefs.getString(glucoseGlanceScopeKey) != scope)
    return;
  final lease = AppleActivitySignalLease(scope, session);
  if (!lease.valid(scope, DateTime.now().millisecondsSinceEpoch) ||
      !session.matches(
        await const GlucoseGlancePlatform().liveActivitySession(scope),
      ))
    return;
  if (!await prefs.setBool(_pending(uid), true) ||
      !await prefs.setString(appleActivitySignalLeaseKey, lease.encode()))
    return;
  await _reconcile(prefs, force: true);
});

Future<void> stopAppleActivitySignalLease() => _serial(() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final lease = AppleActivitySignalLease.parse(
    prefs.getString(appleActivitySignalLeaseKey),
  );
  final uid = glucoseGlanceScopeOwner(lease?.scope);
  if (uid != null && !await prefs.setBool(_pending(uid), true)) {
    throw StateError('Could not persist Activity signal revoke');
  }
  await prefs.remove(appleActivitySignalLeaseKey);
  await prefs.remove(_registeredKey);
  final currentUid = FirebaseAuth.instance.currentUser?.uid;
  if (currentUid != null && prefs.getBool(_pending(currentUid)) == true) {
    await _revoke(prefs, currentUid);
  }
});

Future<void> reconcileAppleActivitySignals({bool force = false}) =>
    _serial(() async {
      if (!_supported) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      await _reconcile(prefs, force: force);
    });

Future<void> _revoke(SharedPreferences prefs, String uid) async {
  final fence = SqliteChatGuardFence();
  try {
    final sequence = await fence.nextRegistration();
    final revoked =
        await FirestoreFamilyPushDevices(
              FirebaseFirestore.instance,
              () => FirebaseAuth.instance.currentUser?.uid,
            )
            .setRegistration(
              channel: FamilyPushChannel.glucose,
              uid: uid,
              installationId: sequence['installationId'] as String,
              counter: sequence['counter'] as int,
              token: null,
              enabled: false,
            )
            .timeout(const Duration(seconds: 10));
    if (revoked) await prefs.remove(_pending(uid));
  } catch (_) {
    // Lease expires on the server even if the account signs out offline.
  } finally {
    await fence.close();
  }
}

Future<void> _reconcile(SharedPreferences prefs, {required bool force}) async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  final raw = prefs.getString(appleActivitySignalLeaseKey);
  final lease = AppleActivitySignalLease.parse(raw);
  final scope = prefs.getString(glucoseGlanceScopeKey);
  final now = DateTime.now().millisecondsSinceEpoch;
  final platform = const GlucoseGlancePlatform();
  if (uid == null ||
      lease == null ||
      !lease.valid(scope, now) ||
      glucoseGlanceScopeOwner(scope) != uid ||
      scope == null ||
      !lease.session.matches(await platform.liveActivitySession(scope))) {
    final owner = glucoseGlanceScopeOwner(lease?.scope);
    if (owner != null && !await prefs.setBool(_pending(owner), true)) return;
    await prefs.remove(appleActivitySignalLeaseKey);
    await prefs.remove(_registeredKey);
    if (uid != null && prefs.getBool(_pending(uid)) == true)
      await _revoke(prefs, uid);
    return;
  }
  if (!force &&
      prefs.getString(_registeredKey) == raw &&
      prefs.getBool(_pending(uid)) != true)
    return;

  final url = prefs.getString(nightscoutUrlKey) ?? '';
  final sourceToken = prefs.getString(nightscoutTokenKey) ?? '';
  Future<bool> current() async {
    await prefs.reload();
    return FirebaseAuth.instance.currentUser?.uid == uid &&
        prefs.getString(glucoseGlanceScopeKey) == scope &&
        prefs.getString(appleActivitySignalLeaseKey) == raw &&
        lease.valid(scope, DateTime.now().millisecondsSinceEpoch) &&
        (prefs.getString(nightscoutUrlKey) ?? '') == url &&
        (prefs.getString(nightscoutTokenKey) ?? '') == sourceToken &&
        lease.session.matches(await platform.liveActivitySession(scope));
  }

  final member = await readGlanceMembership(
    FirebaseFirestore.instance,
    uid,
  ).timeout(const Duration(seconds: 8));
  if (member == null ||
      member.role != 'managingCaregiver' ||
      scope.split('|').first !=
          encodeGlanceBinding(
            uid,
            member.familyId,
            member.epoch,
            url,
            sourceToken,
          ) ||
      !await glucoseSharingAllowed(
        FirebaseFirestore.instance,
        member.familyId,
      ).timeout(const Duration(seconds: 8)) ||
      !await current())
    return;
  final token = await FirebaseMessaging.instance.getToken().timeout(
    const Duration(seconds: 8),
  );
  if (token == null || !await current()) return;
  final fence = SqliteChatGuardFence();
  try {
    final sequence = await fence.nextRegistration();
    if (!await prefs.setBool(_pending(uid), true)) return;
    final registered =
        await FirestoreFamilyPushDevices(
              FirebaseFirestore.instance,
              () => FirebaseAuth.instance.currentUser?.uid,
            )
            .setRegistration(
              channel: FamilyPushChannel.glucose,
              uid: uid,
              installationId: sequence['installationId'] as String,
              counter: sequence['counter'] as int,
              token: token,
              enabled: true,
              familyId: member.familyId,
              epoch: member.epoch,
              glucoseAppleFallbackUntil: lease.expiresAtMs,
            )
            .timeout(const Duration(seconds: 10));
    if (registered && await current()) {
      await prefs.setString(_registeredKey, raw!);
      await prefs.remove(_pending(uid));
    }
  } finally {
    await fence.close();
  }
}
