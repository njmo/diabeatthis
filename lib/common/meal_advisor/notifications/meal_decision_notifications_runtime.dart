import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data/provider/shared_prefs_provider.dart';
import '../../../core/notifications/family_push_token_retirement.dart';
import '../../../features/family_chat/data/family_chat_database_provider.dart';
import '../../../features/family_chat/data/family_chat_local_store_provider.dart';
import '../../../features/family_chat/data/firestore_family_chat_reads.dart';
import '../../../features/family_chat/data/firestore_family_push_devices.dart';
import '../../app_mode/application_device_mode.dart';
import '../../auth/google_authentication_providers.dart';
import '../../family/family_providers.dart';
import '../../notifications/firebase_background_handler.dart';
import '../meal_decision_eligibility.dart';
import '../meal_decision_preferences_provider.dart';
import '../remote/meal_decision_remote_controller.dart';
import 'meal_decision_notification_eligibility.dart';
import 'meal_decision_push.dart';
import 'notification_token_serial_queue.dart';

final mealDecisionNotificationsProvider = Provider<void>((ref) {
  if (kIsWeb ||
      !{
        TargetPlatform.android,
        TargetPlatform.iOS,
      }.contains(defaultTargetPlatform) ||
      Firebase.apps.isEmpty) {
    return;
  }
  final configured = ref.watch(initialConfigurationDoneProvider).asData?.value;
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final mode = ref.watch(applicationDeviceModeProvider).asData?.value;
  final preferencesReady = ref.watch(sharedPrefsProvider).asData != null;
  final preferences = ref.watch(mealDecisionPreferencesProvider);
  if (uid == null || configured == null) return;
  var enabled = false;
  var revoke = true;
  if (configured) {
    if (mode == null || !preferencesReady) {
      // Unknown settings do not authorize delivery or token changes.
      revoke = false;
    } else {
      final paired = ref.watch(
        secureFamilyStatusProvider(uid).select(
          (value) => value.asData == null
              ? null
              : mealDecisionFamilyPaired(mode, value.asData!.value),
        ),
      );
      if (paired == null) {
        revoke = false;
      } else {
        enabled = paired && mealDecisionEnabled(mode, preferences);
      }
    }
  }
  final firestore = ref.watch(familyChatDatabaseProvider);
  if (firestore == null) return;
  final runtime = MealDecisionNotificationsRuntime(
    enabled,
    revoke: revoke,
    registerSdk: (uid, token, active) async {
      String? currentUid() =>
          ref.mounted ? FirebaseAuth.instance.currentUser?.uid : null;
      if (currentUid() != uid) return;
      final fence = ref.read(familyChatLocalStoreProvider).fence;
      final scope = active
          ? await FirestoreFamilyChatReads(
              firestore,
              currentUid,
            ).fetchSettings(uid)
          : null;
      if (currentUid() != uid) return;
      final sequence = await fence.nextRegistration();
      await FirestoreFamilyPushDevices(firestore, currentUid).setRegistration(
        channel: FamilyPushChannel.decision,
        uid: uid,
        installationId: sequence['installationId'] as String,
        counter: sequence['counter'] as int,
        token: token,
        enabled: active,
        familyId: scope?['familyId'] as String?,
        epoch: scope?['epoch'] as String?,
      );
    },
    shouldShowForegroundPush: (requestId) {
      if (mode != ApplicationDeviceMode.caregiver) return true;
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        return false;
      }
      final inbox = ref.read(mealDecisionRemoteControllerProvider);
      if (inbox.accountUid != uid || inbox.loading || inbox.failed) return true;
      final request = inbox.byId(requestId);
      return request == null ||
          (request.pending &&
              request.status == 'waiting' &&
              request.claimAvailable);
    },
    afterForegroundPush: (requestId) async {
      if (!ref.mounted) return;
      await ref.read(mealDecisionRemoteControllerProvider.notifier).refresh();
      if (!ref.mounted || mode != ApplicationDeviceMode.caregiver) return;
      final inbox = ref.read(mealDecisionRemoteControllerProvider);
      if (inbox.failed || inbox.loading || inbox.accountUid != uid) return;
      final request = inbox.byId(requestId);
      final member = request?.members.where((m) => m['uid'] == uid).firstOrNull;
      if (request == null ||
          !request.pending ||
          request.status != 'waiting' ||
          member?['status'] == 'declined' ||
          (request.claimedByUid != null && !request.claimAvailable)) {
        await cancelMealDecisionNotification(requestId);
      }
    },
  );
  ref.onDispose(runtime.dispose);
  runtime.start();
});

class MealDecisionNotificationsRuntime {
  MealDecisionNotificationsRuntime(
    this.enabled, {
    this.revoke = true,
    this.shouldShowForegroundPush,
    this.afterForegroundPush,
    required this.registerSdk,
  });
  final Future<void> Function(String requestId)? afterForegroundPush;
  final bool Function(String requestId)? shouldShowForegroundPush;
  final bool enabled;
  final bool revoke;
  final Future<void> Function(String uid, String? token, bool enabled)
  registerSdk;
  static final NotificationTokenSerialQueue tokenQueue =
      NotificationTokenSerialQueue();
  StreamSubscription<User?>? authSubscription;
  StreamSubscription<String>? tokenSubscription;
  StreamSubscription<RemoteMessage>? messageSubscription;
  Timer? retry;
  bool disposed = false;
  int generation = 0;

  void start() {
    if (!enabled) {
      scheduleRegistration();
      return;
    }
    FirebaseMessaging.onBackgroundMessage(familyFirebaseBackgroundHandler);
    messageSubscription = FirebaseMessaging.onMessage.listen((message) {
      unawaited(() async {
        final id = message.data['requestId'];
        if (defaultTargetPlatform == TargetPlatform.android &&
            (id is! String || shouldShowForegroundPush?.call(id) != false)) {
          await showMealDecisionPush(message);
        }
        if (id is String) await afterForegroundPush?.call(id);
      }());
    });
    tokenSubscription = FirebaseMessaging.instance.onTokenRefresh.listen(
      (_) => scheduleRegistration(),
    );
    authSubscription = FirebaseAuth.instance.authStateChanges().listen((_) {
      generation++;
      scheduleRegistration();
    });
  }

  void scheduleRegistration() {
    final expectedGeneration = generation;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    unawaited(
      tokenQueue
          .run(
            deleteToken: FirebaseMessaging.instance.deleteToken,
            operation: () async {
              if (disposed ||
                  generation != expectedGeneration ||
                  uid == null ||
                  FirebaseAuth.instance.currentUser?.uid != uid) {
                return;
              }
              await register(uid, expectedGeneration);
            },
          )
          .catchError((Object _) {
            if (!disposed) {
              retry?.cancel();
              retry = Timer(const Duration(seconds: 30), scheduleRegistration);
            }
          }),
    );
  }

  Future<void> register(String uid, int expectedGeneration) async {
    if (disposed || generation != expectedGeneration) return;
    if (!enabled && !revoke) return;
    try {
      final messaging = FirebaseMessaging.instance;
      final storage = SharedPreferencesAsync();
      await MealDecisionNotificationEligibility().set(uid, enabled);
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      final key = 'meal_decision_registered_token:$uid';
      if (enabled && defaultTargetPlatform == TargetPlatform.iOS) {
        final settings = await messaging.getNotificationSettings();
        final permission =
            settings.authorizationStatus == AuthorizationStatus.notDetermined
            ? await messaging.requestPermission()
            : settings;
        if (permission.authorizationStatus == AuthorizationStatus.denied) {
          return;
        }
        if (await messaging.getAPNSToken() == null) {
          throw StateError('APNs token is still unavailable');
        }
      }
      if (enabled) {
        await FamilyPushTokenRetirement.retry(
          messaging.deleteToken,
        ).timeout(const Duration(seconds: 4));
      }
      final token = enabled ? await messaging.getToken() : null;
      if (enabled && token == null) {
        throw StateError('Notification token unavailable');
      }
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      await registerSdk(uid, token, enabled);
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      await storage.remove(key);
      retry?.cancel();
    } catch (_) {
      if (!disposed) {
        retry?.cancel();
        retry = Timer(const Duration(seconds: 30), scheduleRegistration);
      }
    }
  }

  void dispose() {
    disposed = true;
    retry?.cancel();
    unawaited(authSubscription?.cancel());
    unawaited(tokenSubscription?.cancel());
    unawaited(messageSubscription?.cancel());
  }
}
