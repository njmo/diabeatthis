import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/widgets.dart';

import '../../../common/auth/load_firebase_callable_identity.dart';
import '../../../common/backend/authenticated_callable_transport.dart';
import '../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import '../../family_chat/data/family_chat_guard_fence.dart';
import 'caregiver_glucose_fetcher.dart';
import 'apple_watch_provision.dart';
import 'glucose_glance_platform.dart';
import 'glucose_glance_runtime.dart';
import 'glucose_glance_scope.dart';

/// Deliberate release gate: staging must enable both server and client.
const appleWidgetPushClientEnabled = bool.fromEnvironment(
  'APPLE_WIDGET_PUSH_CLIENT_ENABLED',
);
const appleWidgetIntentKey = 'apple-widget-glance-intent';
const _digestKey = 'apple-widget-glance-token-digest';
String _pending(String uid) => 'apple-widget-glance-revoke-$uid';
const appleWatchIntentKey = 'apple-watch-glance-intent';
const appleWatchEpochKey = 'apple-watch-glance-epoch';
const appleWatchFenceKey = 'apple-watch-glance-fence';
String _watchProvision(String uid) => 'apple-watch-glance-provision-$uid';
String _watchAck(String uid) => 'apple-watch-glance-ack-$uid';
String _watchPrepared(String uid) => 'apple-watch-glance-prepared-$uid';
bool _watchDisableRequested = false;
String _watchPending(String uid) => 'apple-watch-glance-revoke-$uid';

Future<void> _queue = Future.value();
Future<void> _serial(Future<void> Function() action) {
  final next = _queue.then((_) => action());
  _queue = next.catchError((Object _) {});
  return next;
}

Future<bool> appleWidgetBackgroundSupported() async =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.iOS &&
    appleWidgetPushClientEnabled &&
    Firebase.apps.isNotEmpty &&
    await const GlucoseGlancePlatform().widgetPushSupported() &&
    await const GlucoseGlancePlatform().widgetPushProject() ==
        Firebase.app().options.projectId;

Future<Map<String, dynamic>> _call(
  String uid,
  String operation,
  Map<String, Object?> payload, {
  Future<bool> Function()? allowRequest,
}) async {
  final client = http.Client();
  try {
    final transport = AuthenticatedCallableTransport(
      client: client,
      projectId: Firebase.app().options.projectId,
      currentUid: () => FirebaseAuth.instance.currentUser?.uid,
      identity: loadFirebaseCallableIdentity,
    );
    return await transport.call(
      'registerAppleGlucoseWidgetV1',
      {'operation': operation, 'payload': payload},
      expectedUid: uid,
      allowRequest: allowRequest,
    );
  } finally {
    client.close();
  }
}

/// Only a durable explicit user opt-in may establish this separate channel.
Future<void> setAppleWidgetBackground(bool enabled) => _serial(() async {
  if (!await appleWidgetBackgroundSupported()) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final scope = prefs.getString(glucoseGlanceScopeKey);
  if (!enabled) {
    await _disable(prefs, scope ?? prefs.getString(appleWidgetIntentKey));
    return;
  }
  if (scope == null ||
      glucoseGlanceScopeOwner(scope) !=
          FirebaseAuth.instance.currentUser?.uid ||
      (prefs.getString(nightscoutTokenKey) ?? '').trim().isEmpty) {
    throw StateError('Read-only Nightscout token and consent required');
  }
  if (!await prefs.setString(appleWidgetIntentKey, scope)) {
    throw StateError('Could not save background opt-in');
  }
  await _reconcile(prefs);
});

Future<void> reconcileAppleWidgetBackground() => _serial(() async {
  if (!await appleWidgetBackgroundSupported()) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  await _reconcile(prefs);
});

/// Scope cleanup fences the native credential before attempting remote revoke.
Future<void> disableAppleWidgetBackground(String? scope) => _serial(() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  await _disableWatch(prefs, scope ?? prefs.getString(appleWatchIntentKey));
  await _disable(prefs, scope ?? prefs.getString(appleWidgetIntentKey));
});

Future<void> _disable(SharedPreferences prefs, String? scope) async {
  if (scope == null) return;
  final owner = glucoseGlanceScopeOwner(scope);
  if (prefs.getString(appleWidgetIntentKey) == scope) {
    // Persist the pending remote revoke before removing the durable intent.
    if (owner != null) await prefs.setBool(_pending(owner), true);
    await prefs.remove(appleWidgetIntentKey);
    await prefs.remove(_digestKey);
  }
  await const GlucoseGlancePlatform().clearWidgetCredentials(scope);
  if (owner != null &&
      FirebaseAuth.instance.currentUser?.uid == owner &&
      prefs.getBool(_pending(owner)) == true) {
    await _revoke(prefs, owner);
  }
}

Future<void> _revoke(SharedPreferences prefs, String uid) async {
  final fence = SqliteChatGuardFence();
  try {
    final sequence = await fence.nextRegistration();
    final result = await _call(uid, 'revoke', {
      'installation': sequence['installationId'],
      'kind': 'iphone',
      'counter': sequence['counter'],
    });
    if (result['revoked'] == true) await prefs.remove(_pending(uid));
  } catch (_) {
    // A later foreground event retries the revoke for the same account.
  } finally {
    await fence.close();
  }
}

Future<void> _reconcile(SharedPreferences prefs) async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  final scope = prefs.getString(glucoseGlanceScopeKey);
  final intent = prefs.getString(appleWidgetIntentKey);
  if (uid == null) return;
  if (scope == null ||
      intent != scope ||
      glucoseGlanceScopeOwner(scope) != uid) {
    if (intent != null && intent != scope) {
      await _disable(prefs, intent);
    } else if (prefs.getBool(_pending(uid)) == true) {
      await _revoke(prefs, uid);
    }
    return;
  }
  final platform = const GlucoseGlancePlatform();
  final apnsToken = await platform.widgetPushToken();
  if (apnsToken == null) {
    await platform.clearWidgetCredentials(scope);
    if (prefs.getBool(_pending(uid)) == true ||
        prefs.getString(_digestKey) != null) {
      await prefs.setBool(_pending(uid), true);
      await prefs.remove(_digestKey);
      await _revoke(prefs, uid);
    }
    return;
  }
  final tokenDigest = sha256.convert(utf8.encode(apnsToken)).toString();
  final expiry = await platform.widgetCredentialExpiry(scope);
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (prefs.getString(_digestKey) == tokenDigest &&
      expiry != null &&
      expiry > nowMs + const Duration(hours: 1).inMilliseconds &&
      prefs.getBool(_pending(uid)) != true) {
    return;
  }
  final url = prefs.getString(nightscoutUrlKey) ?? '';
  final sourceToken = prefs.getString(nightscoutTokenKey) ?? '';
  secureNightscoutBase(url);
  if (sourceToken.trim().isEmpty) return;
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
          )) {
    await _disable(prefs, scope);
    return;
  }
  Future<bool> current() async {
    await prefs.reload();
    return FirebaseAuth.instance.currentUser?.uid == uid &&
        prefs.getString(glucoseGlanceScopeKey) == scope &&
        prefs.getString(appleWidgetIntentKey) == scope &&
        (prefs.getString(nightscoutUrlKey) ?? '') == url &&
        (prefs.getString(nightscoutTokenKey) ?? '') == sourceToken &&
        await platform.widgetPushToken() == apnsToken;
  }

  if (!await current()) return;
  final fence = SqliteChatGuardFence();
  try {
    final sequence = await fence.nextRegistration();
    final registration = <String, Object?>{
      'installation': sequence['installationId'],
      'kind': 'iphone',
      'token': apnsToken,
      'counter': sequence['counter'],
      'familyId': member.familyId,
      'epoch': member.epoch,
    };
    if (!await prefs.setBool(_pending(uid), true)) return;
    final ticket = await _call(
      uid,
      'issue',
      registration,
      allowRequest: current,
    );
    final ticketValue = ticket['ticket'];
    if (ticketValue is! String || !await current()) return;
    final result = await _call(uid, 'register', {
      'registration': registration,
      'ticket': ticketValue,
    }, allowRequest: current);
    final grant = result['grant'];
    final expiresAt = result['expiresAt'];
    if (grant is! String || expiresAt is! int || !await current()) return;
    final saved = await platform.installWidgetCredentials(
      scope: scope,
      sourceURL: url,
      sourceToken: sourceToken.trim(),
      grant: grant,
      expectedToken: apnsToken,
      expiresAtMs: expiresAt,
    );
    if (saved && await current()) {
      await prefs.setString(_digestKey, tokenDigest);
      await prefs.remove(_pending(uid));
    } else {
      await platform.clearWidgetCredentials(scope);
    }
  } catch (_) {
    // No secrets/logs. Local foreground widget remains functional; reconcile
    // retries pending registration with a larger installation counter.
  } finally {
    await fence.close();
  }
}

/// The watch is provisioned only when the user separately enables it here and
/// taps Connect on the active, paired watch. No credential in WC context.
Future<void> setAppleWatchBackground(bool enabled) {
  // Do not let a queued registration send a response after explicit disable.
  if (!enabled) _watchDisableRequested = true;
  return _serial(() async {
    if (!await appleWidgetBackgroundSupported()) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final scope = prefs.getString(glucoseGlanceScopeKey);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (!enabled) {
      await _disableWatch(prefs, prefs.getString(appleWatchIntentKey));
      return;
    }
    if (uid == null ||
        scope == null ||
        glucoseGlanceScopeOwner(scope) != uid ||
        (prefs.getString(nightscoutTokenKey) ?? '').trim().isEmpty) {
      throw StateError('Read-only Nightscout token and consent required');
    }
    await _reconcileWatch(prefs);
    if (prefs.getString(appleWatchFenceKey) != null ||
        prefs.getBool(_watchPending(uid)) == true ||
        prefs.getString(_watchProvision(uid)) != null) {
      throw StateError('Complete pending Watch revocation first');
    }
    secureNightscoutBase(prefs.getString(nightscoutUrlKey) ?? '');
    if (prefs.getString(appleWatchIntentKey) != scope ||
        prefs.getString(appleWatchEpochKey) == null) {
      final epoch = const Uuid().v4();
      if (!await prefs.setString(appleWatchEpochKey, epoch) ||
          !await prefs.setString(appleWatchIntentKey, scope)) {
        throw StateError('Could not persist Apple Watch opt-in');
      }
    }
    if (!await const GlucoseGlancePlatform().setWatchDirectEpoch(
      scope,
      prefs.getString(appleWatchEpochKey),
    )) {
      await _disableWatch(prefs, scope);
      throw StateError('Apple Watch unavailable');
    }
    _watchDisableRequested = false;
  });
}

Future<bool> _revokeWatch(SharedPreferences prefs, String uid) async {
  final fence = SqliteChatGuardFence();
  try {
    final sequence = await fence.nextRegistration();
    final result = await _call(uid, 'revoke', {
      'installation': sequence['installationId'],
      'kind': 'watch',
      'counter': sequence['counter'],
    });
    if (result['revoked'] == true) {
      await prefs.remove(_watchPending(uid));
      await prefs.remove(_watchProvision(uid));
      await prefs.remove(_watchAck(uid));
      await prefs.remove(_watchPrepared(uid));
      return true;
    }
  } catch (_) {
    // Retry when this account is next active.
  } finally {
    await fence.close();
  }
  return false;
}

Future<void> _disableWatch(SharedPreferences prefs, String? scope) async {
  scope ??= prefs.getString(appleWatchFenceKey);
  if (scope == null ||
      (prefs.getString(appleWatchIntentKey) != scope &&
          prefs.getString(appleWatchFenceKey) != scope))
    return;
  final uid = glucoseGlanceScopeOwner(scope);
  // Keep a distinct durable native-fence retry marker until the context is
  // confirmed cleared, even if the remote revocation succeeds earlier.
  if (!await prefs.setString(appleWatchFenceKey, scope) ||
      (uid != null && !await prefs.setBool(_watchPending(uid), true))) {
    throw StateError('Could not persist Watch revocation');
  }
  try {
    if (!await const GlucoseGlancePlatform().setWatchDirectEpoch(scope, null)) {
      throw StateError('Watch fence not confirmed');
    }
    if (prefs.getString(appleWatchIntentKey) == scope) {
      await prefs.remove(appleWatchIntentKey);
      await prefs.remove(appleWatchEpochKey);
    }
    await prefs.remove(appleWatchFenceKey);
  } finally {
    if (uid != null && FirebaseAuth.instance.currentUser?.uid == uid) {
      await _revokeWatch(prefs, uid);
    }
  }
}

Future<void> reconcileAppleWatchBackground() => _serial(() async {
  if (!await appleWidgetBackgroundSupported()) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  await _reconcileWatch(prefs);
});

Future<void> _reconcileWatch(SharedPreferences prefs) async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  final scope = prefs.getString(glucoseGlanceScopeKey);
  final intent = prefs.getString(appleWatchIntentKey);
  final epoch = prefs.getString(appleWatchEpochKey);
  final localFence = prefs.getString(appleWatchFenceKey);
  if (localFence != null) {
    await _disableWatch(prefs, localFence);
  } else if (intent != null &&
      (intent != scope ||
          uid == null ||
          glucoseGlanceScopeOwner(intent) != uid ||
          epoch == null)) {
    await _disableWatch(prefs, intent);
  } else if (intent != null && epoch != null) {
    await const GlucoseGlancePlatform().setWatchDirectEpoch(intent, epoch);
  }
  if (uid != null) {
    final pending = prefs.getString(_watchProvision(uid));
    if (pending != null &&
        AppleWatchProvision.parse(
              pending,
            )?.validAt(DateTime.now().millisecondsSinceEpoch) !=
            true) {
      await prefs.setBool(_watchPending(uid), true);
    }
    if (prefs.getBool(_watchPending(uid)) == true)
      await _revokeWatch(prefs, uid);
  }
}

/// The watch ACK is accepted only for the pending live request and current
/// opt-in. The deadline also bounds orphaned grant cleanup after crashes.
Future<bool> acknowledgeAppleWatchGlucose(
  String epoch,
  String nonce,
  String phase,
) async {
  var accepted = false;
  await _serial(() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final scope = prefs.getString(glucoseGlanceScopeKey);
    if (uid == null ||
        scope == null ||
        _watchDisableRequested ||
        glucoseGlanceScopeOwner(scope) != uid ||
        prefs.getString(appleWatchIntentKey) != scope ||
        prefs.getString(appleWatchEpochKey)?.toLowerCase() !=
            epoch.toLowerCase() ||
        prefs.getString(appleWatchFenceKey) != null ||
        prefs.getBool(_watchPending(uid)) == true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      return;
    final now = DateTime.now().millisecondsSinceEpoch;
    bool matches(String? record) =>
        AppleWatchProvision.parse(record)?.matches(nonce, now) == true;
    final pending = prefs.getString(_watchProvision(uid));
    if (phase == 'prepared') {
      accepted =
          matches(pending) &&
          await prefs.setString(_watchPrepared(uid), nonce.toLowerCase());
    } else if (phase == 'activated') {
      if (matches(pending) &&
          prefs.getString(_watchPrepared(uid)) == nonce.toLowerCase()) {
        // Keep a short-lived acknowledgement receipt for a lost WC reply.
        if (await prefs.setString(_watchAck(uid), pending!)) {
          accepted = await prefs.remove(_watchProvision(uid));
          if (accepted) await prefs.remove(_watchPrepared(uid));
        }
      } else if (pending == null) {
        accepted = matches(prefs.getString(_watchAck(uid)));
      }
    }
  });
  return accepted;
}

/// Invoked only by the paired WCSession live reply path while Runner is active.
Future<Map<String, Object?>?> provisionAppleWatchGlucose(
  String epoch,
  String apnsToken,
  String nonce,
) async {
  Map<String, Object?>? reply;
  await _serial(() async {
    if (!await appleWidgetBackgroundSupported() ||
        !RegExp(r'^(?:[0-9a-f]{2}){16,128}$').hasMatch(apnsToken) ||
        !RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(nonce))
      return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final scope = prefs.getString(glucoseGlanceScopeKey);
    final url = prefs.getString(nightscoutUrlKey) ?? '';
    final sourceToken = prefs.getString(nightscoutTokenKey) ?? '';
    if (scope == null ||
        uid == null ||
        glucoseGlanceScopeOwner(scope) != uid ||
        sourceToken.trim().isEmpty)
      return;
    secureNightscoutBase(url);
    Future<bool> current() async {
      await prefs.reload();
      return WidgetsBinding.instance.lifecycleState ==
              AppLifecycleState.resumed &&
          FirebaseAuth.instance.currentUser?.uid == uid &&
          prefs.getString(glucoseGlanceScopeKey) == scope &&
          prefs.getString(appleWatchIntentKey) == scope &&
          prefs.getString(appleWatchEpochKey)?.toLowerCase() ==
              epoch.toLowerCase() &&
          prefs.getString(nightscoutUrlKey) == url &&
          prefs.getString(nightscoutTokenKey) == sourceToken &&
          prefs.getBool(_watchPending(uid)) != true &&
          prefs.getString(appleWatchFenceKey) == null &&
          !_watchDisableRequested;
    }

    if (!await current() || prefs.getString(_watchProvision(uid)) != null)
      return;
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
        !await current())
      return;
    final fence = SqliteChatGuardFence();
    try {
      final sequence = await fence.nextRegistration();
      final registration = <String, Object?>{
        'installation': sequence['installationId'],
        'kind': 'watch',
        'token': apnsToken,
        'counter': sequence['counter'],
        'familyId': member.familyId,
        'epoch': member.epoch,
      };
      final ticket = await _call(
        uid,
        'issue',
        registration,
        allowRequest: current,
      );
      final value = ticket['ticket'];
      if (value is! String || !await current()) return;
      final pending = AppleWatchProvision.start(
        nonce,
        DateTime.now().millisecondsSinceEpoch,
      );
      if (pending == null ||
          !await prefs.setString(_watchProvision(uid), pending.encode()))
        return;
      final result = await _call(uid, 'register', {
        'registration': registration,
        'ticket': value,
      }, allowRequest: current);
      if (result['grant'] is! String ||
          result['expiresAt'] is! int ||
          !await current())
        return;
      reply = {
        'sourceURL': url,
        'sourceToken': sourceToken.trim(),
        'grant': result['grant'],
        'expiresAtMs': result['expiresAt'],
      };
    } finally {
      await fence.close();
    }
  });
  return reply;
}
