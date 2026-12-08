import '../../../core/firebase/local_family_firebase.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../../family_sync/active_child_device_guard.dart';
import '../../notifications/firebase_background_handler.dart';
import '../meal_decision_eligibility.dart';
import '../meal_decision_preferences_provider.dart';
import '../remote/meal_decision_remote_controller.dart';
import 'meal_decision_notification_eligibility.dart';
import 'meal_decision_push.dart';
import 'notification_token_serial_queue.dart';
import 'pending_meal_decision_pushes.dart';

final mealDecisionNotificationsProvider = Provider<void>((ref) {
  if (localFamilyFirebaseEnabled ||
      kIsWeb ||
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
    deviceAdmission: mode == ApplicationDeviceMode.patient
        ? ref.watch(familyDeviceAdmissionStatusProvider)
        : null,
    verifyPendingChildRequest: mode == ApplicationDeviceMode.patient
        ? (requestId) async {
            String? currentUid() =>
                ref.mounted ? FirebaseAuth.instance.currentUser?.uid : null;
            const denied = FamilyDeviceAdmissionState.denied;
            const unavailable = FamilyDeviceAdmissionState.unavailable;
            if (currentUid() != uid) return denied;
            try {
              final scope = await FirestoreFamilyChatReads(
                firestore,
                currentUid,
              ).fetchSettings(uid).timeout(const Duration(seconds: 5));
              final family = scope['familyId'];
              final epoch = scope['epoch'];
              if (currentUid() != uid ||
                  family is! String ||
                  family.isEmpty ||
                  family.contains('/') ||
                  epoch is! String) {
                return denied;
              }
              final snapshot = await firestore
                  .doc('families/$family/requests/$requestId')
                  .get(const GetOptions(source: Source.server))
                  .timeout(const Duration(seconds: 4));
              if (currentUid() != uid) return denied;
              if (snapshot.metadata.isFromCache ||
                  snapshot.metadata.hasPendingWrites)
                return unavailable;
              final data = snapshot.data();
              final expiresAt = data?['expiresAt'];
              if (data?['senderUid'] != uid ||
                  data?['senderEpoch'] != epoch ||
                  data?['type'] != 'mealDecision' ||
                  data?['status'] != 'answered' ||
                  expiresAt is! Timestamp ||
                  !expiresAt.toDate().isAfter(DateTime.now())) {
                return denied;
              }
              return FamilyDeviceAdmissionState.admitted;
            } on FirebaseException catch (error) {
              return currentUid() != uid ||
                      error.code == 'permission-denied' ||
                      error.code == 'unauthenticated'
                  ? denied
                  : unavailable;
            } catch (_) {
              return currentUid() != uid ? denied : unavailable;
            }
          }
        : null,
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
  if (mode == ApplicationDeviceMode.patient && configured) {
    ref.listen(familyDeviceAdmissionChangesProvider(uid), (_, next) {
      if (next.hasValue) runtime.scheduleRegistration();
    });
  }
  ref.onDispose(runtime.dispose);
  runtime.start();
});

class MealDecisionNotificationsRuntime {
  MealDecisionNotificationsRuntime(
    this.enabled, {
    this.revoke = true,
    this.deviceAdmission,
    this.verifyPendingChildRequest,
    this.shouldShowForegroundPush,
    this.afterForegroundPush,
    required this.registerSdk,
  });
  final Future<void> Function(String requestId)? afterForegroundPush;
  final bool Function(String requestId)? shouldShowForegroundPush;
  final bool enabled;
  final bool revoke;
  final FamilyDeviceAdmissionCheck? deviceAdmission;
  final Future<FamilyDeviceAdmissionState> Function(String requestId)?
  verifyPendingChildRequest;
  final Future<void> Function(String uid, String? token, bool enabled)
  registerSdk;
  static final NotificationTokenSerialQueue tokenQueue =
      NotificationTokenSerialQueue();
  StreamSubscription<User?>? authSubscription;
  StreamSubscription<String>? tokenSubscription;
  StreamSubscription<RemoteMessage>? messageSubscription;
  Timer? retry;
  Timer? _deferredRetry;
  bool _deferredRunning = false;
  int _deferredFailures = 0;
  final _registrationGate = FamilyPushRegistrationGate();
  AppLifecycleListener? registrationLifecycle;
  int retryFailures = 0;
  bool disposed = false;
  int generation = 0;

  void start() {
    if (localFamilyFirebaseEnabled) return;
    registrationLifecycle = AppLifecycleListener(
      onResume: () {
        if (disposed || !enabled && !revoke) return;
        final force = retry != null;
        retry?.cancel();
        retry = null;
        retryFailures = 0;
        scheduleRegistration(force: force);
        _deferredRetry?.cancel();
        _deferredRetry = null;
        _deferredFailures = 0;
        unawaited(_recoverDeferred());
      },
    );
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
          await showMealDecisionPush(message, deviceAdmission: deviceAdmission);
          final uid = FirebaseAuth.instance.currentUser?.uid;
          if (uid != null && deviceAdmission != null) {
            try {
              if ((await PendingMealDecisionPushes().pending(uid)).isNotEmpty) {
                _scheduleDeferredRetry();
              }
            } catch (_) {
              // Optional recovery metadata must not prevent inbox refresh.
            }
          }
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

  String _registrationIntent(String uid) => '$uid:$enabled:$revoke';

  void scheduleRegistration({bool force = true}) {
    final expectedGeneration = generation;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (disposed ||
        uid == null ||
        !enabled && !revoke ||
        !_registrationGate.shouldCheck(
          _registrationIntent(uid),
          force: force,
          desired: enabled,
          localReady: true,
        ))
      return;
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
              if (_registrationGate.shouldCheck(
                _registrationIntent(uid),
                force: force,
                desired: enabled,
                localReady: true,
              )) {
                await register(uid, expectedGeneration);
              }
            },
          )
          .catchError((Object _) => scheduleRetry()),
    );
  }

  Future<void> register(String uid, int expectedGeneration) async {
    if (disposed || generation != expectedGeneration) return;
    if (!enabled && !revoke) return;
    try {
      final messaging = FirebaseMessaging.instance;
      var active = enabled;
      if (active && deviceAdmission != null) {
        // An unavailable server is not a confirmed revocation. Keep the
        // previous eligibility; incoming child pushes independently require
        // fresh admission before presentation. Retry registration unchanged.
        active = await resolveFamilyPushAdmission(() => deviceAdmission!(uid));
      }
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid)
        return;
      await MealDecisionNotificationEligibility().set(uid, active);
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      final pending = PendingMealDecisionPushes();
      bool isCurrent() =>
          !disposed &&
          generation == expectedGeneration &&
          FirebaseAuth.instance.currentUser?.uid == uid;
      try {
        if (!isCurrent()) return;
        await pending.retainAccount(uid);
        if (!active) await pending.clearPending(uid);
      } catch (_) {
        // Optional notification metadata must not invalidate registration.
      }
      if (!isCurrent()) return;
      // Recovery uses its own bounded retry, never re-registers a token.
      if (active) unawaited(_recoverDeferred());
      if (active && defaultTargetPlatform == TargetPlatform.iOS) {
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
      if (active) {
        await FamilyPushTokenRetirement.retry(
          messaging.deleteToken,
        ).timeout(const Duration(seconds: 4));
      }
      final token = active ? await messaging.getToken() : null;
      if (active && token == null) {
        throw StateError('Notification token unavailable');
      }
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      await registerSdk(uid, token, active);
      if (disposed ||
          generation != expectedGeneration ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      _registrationGate.complete(_registrationIntent(uid));
      retry?.cancel();
      retry = null;
      retryFailures = 0;
    } catch (_) {
      scheduleRetry();
    }
  }

  Future<void> _recoverDeferred() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final expectedGeneration = generation;
    final check = deviceAdmission;
    final verify = verifyPendingChildRequest;
    bool isCurrent() =>
        !disposed &&
        generation == expectedGeneration &&
        FirebaseAuth.instance.currentUser?.uid == uid;
    if (uid == null ||
        !enabled ||
        check == null ||
        verify == null ||
        defaultTargetPlatform != TargetPlatform.android ||
        _deferredRunning ||
        !isCurrent())
      return;
    _deferredRunning = true;
    var needsRetry = false;
    try {
      final pending = PendingMealDecisionPushes();
      for (final requestId in await pending.pending(uid)) {
        if (!isCurrent()) return;
        if (await retryPendingChildMealDecisionPush(
          uid: uid,
          requestId: requestId,
          deviceAdmission: check,
          verifyRequest: verify,
          isCurrent: isCurrent,
        )) {
          needsRetry = true;
          break;
        }
      }
    } catch (_) {
      needsRetry = true;
    } finally {
      _deferredRunning = false;
      if (isCurrent() && needsRetry) {
        _scheduleDeferredRetry();
      } else if (!needsRetry) {
        _deferredFailures = 0;
      }
    }
  }

  void _scheduleDeferredRetry() {
    if (disposed || _deferredRetry != null || _deferredFailures >= 4) return;
    _deferredRetry = Timer(const Duration(seconds: 30), () {
      _deferredRetry = null;
      _deferredFailures++;
      unawaited(_recoverDeferred());
    });
  }

  void scheduleRetry() {
    if (disposed || retry != null) return;
    retry = Timer(familyPushRetryDelay(++retryFailures), () {
      retry = null;
      scheduleRegistration();
    });
  }

  void dispose() {
    disposed = true;
    registrationLifecycle?.dispose();
    retry?.cancel();
    _deferredRetry?.cancel();
    unawaited(authSubscription?.cancel());
    unawaited(tokenSubscription?.cancel());
    unawaited(messageSubscription?.cancel());
  }
}
