import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'glucose_apple_widget_registration.dart';
import 'glucose_glance_runtime.dart';
import 'glucose_glance_platform.dart';
import 'glucose_activity_signal_registration.dart';
import 'glucose_activity_signal_lease.dart';
import 'glucose_glance_settings.dart';

final glucoseGlanceUiRuntimeProvider = Provider.autoDispose<void>((ref) {
  final apple = defaultTargetPlatform == TargetPlatform.iOS;
  if (kIsWeb ||
      (!apple && defaultTargetPlatform != TargetPlatform.android) ||
      Firebase.apps.isEmpty) {
    return;
  }

  Future<void> refresh({
    bool renewRegistration = false,
    bool fromSignal = false,
  }) async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (uid != null &&
          prefs.getBool('glucose-share-revoke-pending-$uid') == true) {
        await setGlucoseSignalSharing(false);
      }
      if (apple &&
          renewRegistration &&
          prefs.getString(glucoseGlanceScopeKey) == null) {
        await clearOrphanedAppleGlance();
      }
      if (!apple &&
          renewRegistration &&
          (prefs.getString(glucoseGlanceScopeKey) != null ||
              (uid != null &&
                  prefs.getBool('glucose-glance-revoke-pending-$uid') ==
                      true))) {
        // Re-establish a previously opted-in slot after token rotation or an
        // older client removed the optional channel; never enable a new scope.
        try {
          await refreshGlucoseRegistration();
        } catch (_) {
          await refreshGlucoseGlance(fromSignal: fromSignal);
        }
      } else {
        await refreshGlucoseGlance(fromSignal: fromSignal);
      }
      if (apple) {
        await reconcileAppleWidgetBackground();
        await reconcileAppleWatchBackground();
        await reconcileAppleActivitySignals();
      }
    } catch (_) {}
  }

  if (apple && appleWidgetPushClientEnabled) {
    const GlucoseGlancePlatform().setWatchProvisionHandler(
      provisionAppleWatchGlucose,
      acknowledge: acknowledgeAppleWatchGlucose,
    );
  }

  Timer? foregroundTimer;
  void updateForegroundTimer(AppLifecycleState? state) {
    foregroundTimer?.cancel();
    foregroundTimer = null;
    if (apple && state == AppLifecycleState.resumed) {
      foregroundTimer = Timer.periodic(const Duration(minutes: 5), (_) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          unawaited(refresh());
        }
      });
    }
  }

  final lifecycle = AppLifecycleListener(
    onResume: () => unawaited(refresh(renewRegistration: true)),
    onStateChange: updateForegroundTimer,
  );
  updateForegroundTimer(WidgetsBinding.instance.lifecycleState);
  final messages = FirebaseMessaging.onMessage.listen((message) {
    if (message.data.length == 1 &&
        message.data['type'] == 'glucose_available') {
      unawaited(refresh(fromSignal: true));
    }
  });
  final tokens = apple && !appleLiveActivitySignalClientEnabled
      ? null
      : FirebaseMessaging.instance.onTokenRefresh.listen((_) async {
          try {
            if (apple) {
              await reconcileAppleActivitySignals(force: true);
              return;
            }
            final prefs = await SharedPreferences.getInstance();
            await prefs.reload();
            if (prefs.getString(glucoseGlanceScopeKey) != null) {
              await refreshGlucoseRegistration();
            }
          } catch (_) {}
        });
  final auth = FirebaseAuth.instance.authStateChanges().listen((user) async {
    try {
      if (user == null) {
        await clearLocalGlucoseGlanceIfSignedOut();
      } else {
        await refresh(renewRegistration: true);
      }
    } catch (_) {}
  });
  ref.onDispose(() {
    foregroundTimer?.cancel();
    if (apple && appleWidgetPushClientEnabled) {
      const GlucoseGlancePlatform().setWatchProvisionHandler(null);
    }
    lifecycle.dispose();
    unawaited(messages.cancel());
    if (tokens != null) unawaited(tokens.cancel());
    unawaited(auth.cancel());
  });
});
