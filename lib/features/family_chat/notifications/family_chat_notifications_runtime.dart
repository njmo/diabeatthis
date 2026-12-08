import '../../../core/firebase/local_family_firebase.dart';
import 'dart:async';
import 'dart:convert';

import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3/common.dart' show SqliteException;

import '../../../app/router/providers/app_router_provider.dart';
import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/app_mode/application_permissions.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family/family_providers.dart';
import '../../../common/family_sync/active_child_device_guard.dart';
import '../../../common/family/presentation/family_management_page.dart';
import '../../../common/l10n/language.dart';
import '../../../common/meal_advisor/notifications/meal_decision_notification_intent.dart';
import '../../../common/notifications/firebase_background_handler.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/logger/logger.dart';
import '../../../core/notifications/family_push_token_retirement.dart';
import '../../family_request/data/family_request_database_provider.dart';
import '../../family_request/domain/family_request.dart';
import '../../family_request/presentation/treatment_acceptance_sheet.dart';
import '../../low_treatment/application/snooze_aaps_carbs_request.dart';
import '../../low_treatment/data/providers/low_treatment_aaps_provider.dart';
import '../application/controllers/family_chat_settings_controller.dart';
import '../application/family_chat_background.dart';
import '../application/family_chat_runtime.dart';
import '../application/family_chat_settings_runtime.dart';
import '../application/family_treatment_aaps_handoff.dart';
import '../application/family_treatment_adapter.dart';
import '../application/family_treatment_consumption_recovery.dart';
import '../application/family_treatment_recovery.dart';
import '../data/family_chat_database_provider.dart';
import '../data/firestore_family_chat_receipts.dart';
import '../data/firestore_family_push_devices.dart';
import '../domain/family_chat_push_reference.dart';
import '../domain/family_treatment_authorization.dart';
import '../family_chat_platform.dart';
import '../presentation/family_chat_page.dart';
import '../presentation/family_treatment_aaps_review.dart';
import '../presentation/models/family_chat_message_view_model.dart';
import 'family_chat_presenter_provider.dart';
import 'family_chat_push.dart';

String? familyChatPushTarget(
  String conversationId,
  String uid,
  Iterable<String> targets,
) {
  if (conversationId == 'family') {
    return targets.contains('family') ? 'family' : null;
  }
  final peers = targets.where((target) => target != 'family' && target != uid);
  if (conversationId == uid) return peers.length == 1 ? peers.single : null;
  return peers.contains(conversationId) ? conversationId : null;
}

typedef FamilyChatTreatmentSheetPresentation = ({
  String? unavailable,
  double? initialQuantity,
  bool quantityEditable,
});

FamilyChatTreatmentSheetPresentation familyChatTreatmentSheetPresentation({
  required Map<String, dynamic> message,
  required int? validUntil,
  required int serverNow,
  required int? recordedMealId,
  required bool locallyAcknowledged,
  required double? lockedQuantity,
  required bool authorized,
  required AppLocalizations strings,
}) {
  final requestStatus = message['treatmentRequestStatus'];
  final unavailable =
      message['treatmentResult'] != null ||
          recordedMealId != null ||
          locallyAcknowledged
      ? strings.familyChatTreatmentAlreadyConfirmed
      : requestStatus == FamilyRequestStatus.expired ||
            (validUntil ?? 0) <= serverNow
      ? strings.familyChatTreatmentExpired
      : requestStatus == FamilyRequestStatus.rejected
      ? strings.familyChatTreatmentAnswerFeelsWell
      : !authorized
      ? strings.familyChatTreatmentUnavailable
      : null;
  return (
    unavailable: unavailable,
    initialQuantity: lockedQuantity,
    quantityEditable: lockedQuantity == null,
  );
}

final familyChatNotificationsProvider = Provider<void>((ref) {
  if (localFamilyFirebaseEnabled ||
      !supportsFamilyChat ||
      Firebase.apps.isEmpty) {
    return;
  }
  if (ref.watch(initialConfigurationDoneProvider).asData?.value != true) return;
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  if (uid == null) return;
  final settings = ref.watch(familyChatSettingsRuntimeProvider);
  bool wantsEnabled() =>
      settings?.allowSession == true && settings?.cachedOnly == false;
  final runtime = ref.watch(familyChatRuntimeProvider);
  final firestore = ref.watch(familyChatDatabaseProvider);
  if (firestore == null) return;
  final sdkDevices = FirestoreFamilyPushDevices(
    firestore,
    () => FirebaseAuth.instance.currentUser?.uid,
  );
  final presenter = ref.watch(familyChatUiPresenterProvider);
  final deviceAdmission = ref.watch(familyDeviceAdmissionProvider);
  final checkDevice = ref.watch(familyDeviceAdmissionStatusProvider);
  var disposed = false, running = false, again = false, forceAgain = false;
  String? lastKey;
  final registrationGate = FamilyPushRegistrationGate();
  var retryFailures = 0;
  Timer? retry;
  Future<void> register({bool force = false}) async {
    if (disposed || (!force && retry != null)) return;
    if (running) {
      again = true;
      forceAgain = forceAgain || force;
      return;
    }
    running = true;
    var phase = 'chat scope';
    try {
      if (FirebaseAuth.instance.currentUser?.uid != uid) return;
      if (settings == null ||
          !wantsEnabled() &&
              settings.controller.admission !=
                  FamilyChatSettingsAdmission.revoked) {
        return;
      }
      final session = runtime.session;
      final registrationScope = session?.scope;
      final desired = wantsEnabled();
      final guard = await runtime.db.activeChat();
      final localReady =
          desired &&
          session?.enabled == true &&
          registrationScope != null &&
          guard['enabled'] == true &&
          guard['uid'] == uid &&
          guard['scope'] == registrationScope;
      final intentKey = jsonEncode([
        uid,
        desired,
        registrationScope,
        localReady,
      ]);
      // Chat-message changes do not warrant a new remote admission check.
      // The shared admission-change stream explicitly forces revalidation.
      if (!registrationGate.shouldCheck(
        intentKey,
        force: force,
        desired: desired,
        localReady: localReady,
      ))
        return;
      var enabled = localReady;
      if (desired) {
        phase = 'device admission';
        final admitted = await resolveFamilyPushAdmission(
          () => checkDevice(uid),
        );
        if (disposed || FirebaseAuth.instance.currentUser?.uid != uid) return;
        if (!admitted) {
          enabled = false; // Revoke this installation, not the whole account.
        } else if (!localReady) {
          return;
        }
      }
      final messaging = FirebaseMessaging.instance;
      phase = 'notification permission';
      if (isCaregiverOnlyPlatform && enabled) {
        final current = await messaging.getNotificationSettings();
        final permissions =
            current.authorizationStatus == AuthorizationStatus.notDetermined
            ? await messaging.requestPermission()
            : current;
        if (permissions.authorizationStatus == AuthorizationStatus.denied) {
          return;
        }
        if (await messaging.getAPNSToken() == null) {
          throw StateError('APNs token is still unavailable');
        }
      }
      if (disposed || FirebaseAuth.instance.currentUser?.uid != uid) return;
      if (enabled) {
        phase = 'token retirement';
        await FamilyPushTokenRetirement.retry(
          messaging.deleteToken,
        ).timeout(const Duration(seconds: 4));
      }
      phase = 'token lookup';
      final token = enabled ? await messaging.getToken() : null;
      if ((enabled && token == null) ||
          disposed ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      final key = jsonEncode([uid, enabled, registrationScope, token]);
      if (!force && key == lastKey) {
        registrationGate.complete(intentKey);
        return;
      }
      final sequence = await runtime.db.fence.nextRegistration();
      if (disposed || FirebaseAuth.instance.currentUser?.uid != uid) return;
      bool hasCurrentScope() =>
          runtime.session == session &&
          session?.scope == registrationScope &&
          session?.enabled == true &&
          wantsEnabled();
      if (enabled && !hasCurrentScope()) return;
      phase = 'device registration';
      final scope = enabled ? jsonDecode(registrationScope!) as List : null;
      await sdkDevices.setRegistration(
        channel: FamilyPushChannel.chat,
        uid: uid,
        installationId: sequence['installationId'] as String,
        counter: sequence['counter'] as int,
        token: token,
        enabled: enabled,
        supportsMessageReference: !isCaregiverOnlyPlatform,
        familyId: scope?[1] as String?,
        epoch: scope?[2] as String?,
      );
      if (!disposed && FirebaseAuth.instance.currentUser?.uid == uid) {
        lastKey = key;
        registrationGate.complete(intentKey);
        retry?.cancel();
        retry = null;
        retryFailures = 0;
      }
    } catch (error) {
      final failure = error is FirebaseException
          ? '${error.plugin}/${error.code}'
          : '${error.runtimeType}';
      Log.w('FamilyChatPush', 'Registration failed at $phase ($failure)');
      if (!disposed) {
        retry?.cancel();
        retry = Timer(familyPushRetryDelay(++retryFailures), () {
          retry = null;
          unawaited(register(force: true));
        });
      }
    } finally {
      running = false;
      if (again && !disposed) {
        again = false;
        final forced = forceAgain;
        forceAgain = false;
        unawaited(register(force: forced));
      }
    }
  }

  void changed() {
    unawaited(register());
  }

  runtime.addListener(changed);
  settings?.addListener(changed);
  ref.listen(familyDeviceAdmissionChangesProvider(uid), (_, next) {
    if (next.hasValue && !disposed) unawaited(register(force: true));
  });
  final registrationLifecycle = AppLifecycleListener(
    onResume: () {
      if (retry != null) {
        retry?.cancel();
        retry = null;
        retryFailures = 0;
        unawaited(register(force: true));
      } else if (isCaregiverOnlyPlatform) {
        unawaited(register(force: true));
      }
    },
  );
  if (!isCaregiverOnlyPlatform) {
    FirebaseMessaging.onBackgroundMessage(familyFirebaseBackgroundHandler);
  }
  final tokens = FirebaseMessaging.instance.onTokenRefresh.listen((_) {
    unawaited(register(force: true));
  });
  final messages = FirebaseMessaging.onMessage.listen((message) {
    if (!isFamilyChatPushReference(message.data)) return;
    Log.d('FamilyChatPush', 'Foreground chat push received');
    unawaited(() async {
      try {
        if (message.data['conversationId'] is String &&
            !message.data.containsKey('messageId')) {
          if (!await deviceAdmission(uid)) return;
          final session = runtime.session;
          if (!disposed &&
              session != null &&
              session.enabled &&
              message.data['uid'] == uid &&
              session.scope ==
                  jsonEncode([
                    uid,
                    message.data['familyId'],
                    message.data['epoch'],
                  ])) {
            await session.synchronize(enqueueAgain: true);
          }
          return;
        }
        final received = await FamilyChatBackground(
          db: runtime.db,
          currentUid: () =>
              disposed ? null : FirebaseAuth.instance.currentUser?.uid,
          presenter: presenter,
          deviceAdmission: deviceAdmission,
          firestoreReceipts: FirestoreFamilyChatReceipts(
            firestore,
            () => disposed ? null : FirebaseAuth.instance.currentUser?.uid,
          ),
          shouldPresent: (_) => !runtime.conversationVisible,
        ).receive(Map<String, dynamic>.from(message.data));
        if (!received) {
          Log.d('FamilyChatPush', 'Foreground push was not accepted');
        }
      } catch (error, stackTrace) {
        final cause = error is DriftRemoteException ? error.remoteCause : error;
        final sqliteCode = cause is SqliteException
            ? ', SQLite code ${cause.extendedResultCode}'
            : '';
        // Exception messages can include SQL arguments with chat data.
        final chatFrames = RegExp(
          r'package:[\w]+/features/family_chat/[\w/]+\.dart:\d+:\d+',
        ).allMatches(stackTrace.toString()).take(4).map((m) => m[0]).join(' ');
        Log.w(
          'FamilyChatPush',
          'Foreground delivery failed (${error.runtimeType}, '
              'cause ${cause.runtimeType}$sqliteCode) $chatFrames',
        );
      }
      if (!disposed) await runtime.session?.synchronize(enqueueAgain: true);
    }());
  });
  // Queued replies and ACKs are retried by the session's single bounded retry
  // lifecycle; a second periodic full sync here would spin on terminal rows.
  ref.onDispose(() {
    disposed = true;
    retry?.cancel();
    registrationLifecycle.dispose();
    runtime.removeListener(changed);
    settings?.removeListener(changed);
    unawaited(tokens.cancel());
    unawaited(messages.cancel());
  });
  scheduleMicrotask(changed);
});

class FamilyChatNotificationRuntime extends ConsumerStatefulWidget {
  const FamilyChatNotificationRuntime({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<FamilyChatNotificationRuntime> createState() =>
      _FamilyChatNotificationRuntimeState();
}

class _FamilyChatNotificationRuntimeState
    extends ConsumerState<FamilyChatNotificationRuntime>
    with WidgetsBindingObserver {
  StreamSubscription<void>? _opens;
  StreamSubscription<String>? _incoming;
  FamilyChatRuntime? _runtime;
  Timer? _retry;
  bool _routing = false, _checkedLaunch = false;
  bool _routeAgain = false;
  StreamSubscription<RemoteMessage>? _remoteOpens;
  StreamSubscription<RemoteMessage>? _remoteFamilyJoins;
  Map<String, dynamic>? _pendingRemoteOpen;
  String? _presentedTreatmentScope;
  final _presentedTreatments = <String>{};

  void _handleRemoteOpen(RemoteMessage message) {
    if (!mounted) return;
    if (message.data['type'] == 'familyJoin') {
      unawaited(_handleFamilyJoin(message, open: true));
      return;
    }
    if (!isCaregiverOnlyPlatform) return;
    if (message.data['type'] != 'familyChat') {
      final id = message.data['requestId'];
      if (message.data.length == 1 &&
          id is String &&
          RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
        unawaited(
          MealDecisionNotificationIntentStore().add(
            MealDecisionNotificationIntent(id, 'open'),
          ),
        );
      }
      return;
    }
    if (!isFamilyChatPushReference(message.data)) return;
    final recipient = message.data['uid'];
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (recipient is! String || (uid != null && recipient != uid)) return;
    _pendingRemoteOpen = message.data;
    unawaited(_drain());
  }

  Future<void> _handleFamilyJoin(
    RemoteMessage message, {
    required bool open,
  }) async {
    final inviteId = message.data['inviteId'];
    if (message.data['type'] != 'familyJoin' ||
        inviteId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(inviteId)) {
      return;
    }
    String? uid() => FirebaseAuth.instance.currentUser?.uid;
    final expectedUid = uid();
    if (expectedUid == null) return;
    try {
      final status = await ref.read(familyStatusReaderProvider)(
        expectedUid: expectedUid,
      );
      final pending = status['pending'];
      if (!mounted ||
          uid() != expectedUid ||
          status['canLeave'] != true ||
          pending is! Map ||
          pending['id'] != inviteId) {
        return;
      }
      final navigator = ref.read(appRouterProvider).navigatorKey.currentState;
      if (navigator == null || !navigator.mounted) return;
      if (open) {
        await navigator.push(
          MaterialPageRoute<void>(builder: (_) => const FamilyManagementPage()),
        );
      } else {
        final routeContext = navigator.context;
        if (!routeContext.mounted) return;
        ScaffoldMessenger.maybeOf(routeContext)?.showSnackBar(
          SnackBar(
            content: Text(routeContext.lang.familyApprovalTitle),
            action: SnackBarAction(
              label: routeContext.lang.familyManagementTitle,
              onPressed: () =>
                  unawaited(_handleFamilyJoin(message, open: true)),
            ),
          ),
        );
      }
    } catch (error) {
      Log.w(
        'FamilyPush',
        'Could not verify family join (${error.runtimeType})',
      );
    }
  }

  Future<void> _checkInitialRemoteOpen() async {
    try {
      final message = await FirebaseMessaging.instance.getInitialMessage();
      if (message != null) _handleRemoteOpen(message);
    } catch (error) {
      Log.w(
        'FamilyChatPush',
        'Remote launch check failed (${error.runtimeType})',
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _opens = familyChatOpenEvents.stream.listen((_) {
      unawaited(_drain());
    });
    _incoming = FamilyChatBackground.unreadChanges.listen((scope) {
      if (_runtime?.session?.scope == scope) unawaited(_drain());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_drain());
  }

  void _changed() {
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_routing) {
      _routeAgain = true;
      return;
    }
    if (!mounted ||
        _routing ||
        Firebase.apps.isEmpty ||
        ref.read(initialConfigurationDoneProvider).asData?.value != true) {
      return;
    }
    final runtime = _runtime, session = _runtime?.session;
    if (runtime == null || session?.enabled != true) return;
    _routing = true;
    try {
      if (_presentedTreatmentScope != session?.scope) {
        _presentedTreatmentScope = session?.scope;
        _presentedTreatments.clear();
      }
      if (!_checkedLaunch) {
        _checkedLaunch = true;
        final launch = await FlutterLocalNotificationsPlugin()
            .getNotificationAppLaunchDetails();
        final response = launch?.notificationResponse;
        if (launch?.didNotificationLaunchApp == true &&
            response != null &&
            familyChatNotificationPayload(response.payload) != null) {
          await handleFamilyChatNotificationResponse(response);
        }
      }
      var remoteOpen = _pendingRemoteOpen;
      final recipient = FirebaseAuth.instance.currentUser?.uid;
      if (remoteOpen != null &&
          (remoteOpen['uid'] != recipient ||
              session!.scope !=
                  jsonEncode([
                    recipient,
                    remoteOpen['familyId'],
                    remoteOpen['epoch'],
                  ]))) {
        _pendingRemoteOpen = null;
        remoteOpen = null;
      }
      final explicitIntent = remoteOpen == null
          ? await runtime.db.metadata('chatOpen')
          : {...remoteOpen, 'scope': session!.scope};
      final autoScope = session?.scope;
      Map<String, dynamic>? automaticIntent;
      if (explicitIntent == null &&
          mounted &&
          session != null &&
          autoScope != null &&
          session.isChild &&
          session.serverVerified &&
          recipient == session.uid &&
          ref.read(permissionsProvider).canRecordLowTreatment &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        final candidates = await runtime.db.pendingIncomingTreatments(
          autoScope,
          session.uid,
          session.serverNow,
        );
        for (final candidate in candidates) {
          final id = candidate['id'];
          final generation = candidate['historyGeneration'] ?? 0;
          if (id is! String ||
              generation is! int ||
              _presentedTreatments.contains(id) ||
              candidate['participants']?[recipient] !=
                  session.config?['epoch'] ||
              !await runtime.db.historyAllows(autoScope, generation) ||
              await runtime.db.hasAuthoredReply(autoScope, session.uid, id)) {
            continue;
          }
          automaticIntent = {
            'uid': recipient,
            'scope': autoScope,
            'messageId': id,
            'historyGeneration': generation,
          };
          break;
        }
      }
      final automatic = automaticIntent != null;
      final intent = explicitIntent ?? automaticIntent;
      if (intent == null) return;
      Future<void> clearIntent() async {
        if (automatic) return;
        if (remoteOpen != null) {
          if (identical(_pendingRemoteOpen, remoteOpen)) {
            _pendingRemoteOpen = null;
          }
          return;
        }
        await runtime.db.customStatement(
          "DELETE FROM chat_metadata WHERE key='chatOpen' AND value=?",
          [jsonEncode(intent)],
        );
      }

      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != session!.uid ||
          intent['uid'] != uid ||
          intent['scope'] != session.scope) {
        await clearIntent();
        return;
      }
      final scope = session.scope!;
      final guard = await runtime.db.activeChat();
      if (guard['enabled'] != true ||
          guard['uid'] != uid ||
          guard['scope'] != scope) {
        return;
      }
      final conversation = intent['conversationId'];
      if (remoteOpen != null &&
          conversation is String &&
          !intent.containsKey('messageId')) {
        var target = familyChatPushTarget(
          conversation,
          session.uid,
          session.targets,
        );
        if (target == null) {
          await session.synchronize(enqueueAgain: true);
          target = familyChatPushTarget(
            conversation,
            session.uid,
            session.targets,
          );
        }
        if (!mounted ||
            runtime.session != session ||
            !session.enabled ||
            session.scope != scope ||
            FirebaseAuth.instance.currentUser?.uid != uid) {
          return;
        }
        if (target == null) {
          await clearIntent();
          return;
        }
        final navigator = ref.read(appRouterProvider).navigatorKey.currentState;
        if (navigator == null) {
          _retry?.cancel();
          _retry = Timer(const Duration(milliseconds: 250), _changed);
          return;
        }
        await clearIntent();
        if (!mounted ||
            runtime.session != session ||
            !session.enabled ||
            session.scope != scope ||
            FirebaseAuth.instance.currentUser?.uid != uid) {
          return;
        }
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => FamilyChatPage(initialTarget: target),
            ),
          ),
        );
        return;
      }
      final id = intent['messageId'];
      final generation = intent['historyGeneration'] ?? 0;
      if (id is! String ||
          generation is! int ||
          (remoteOpen == null &&
              !await runtime.db.historyAllows(scope, generation))) {
        await clearIntent();
        return;
      }
      if (intent['reviewAaps'] == true) {
        if (session.isCaregiver || intent['stamp'] != guard['stamp']) {
          await clearIntent();
          return;
        }
        bool isForeground() =>
            mounted &&
            session.enabled &&
            runtime.session == session &&
            FirebaseAuth.instance.currentUser?.uid == uid &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        if (!isForeground()) return;
        final navigator = ref.read(appRouterProvider).navigatorKey.currentState;
        if (navigator == null) {
          _retry?.cancel();
          _retry = Timer(const Duration(milliseconds: 250), _changed);
          return;
        }
        final handoff = ref.read(familyTreatmentAapsHandoffProvider);
        final subscription = ref.listenManual(
          familyTreatmentExecutorProvider(session),
          (_, _) {},
        );
        try {
          final handled = await handoff.open(
            executor: subscription.read(),
            messageId: id,
            confirm: (pending) =>
                showFamilyTreatmentAapsReview(navigator.context, pending),
            isCurrent: () async {
              final active = await runtime.db.activeChat();
              final current = await runtime.db.metadata('chatOpen');
              return active['enabled'] == true &&
                  active['uid'] == uid &&
                  active['scope'] == scope &&
                  active['stamp'] == guard['stamp'] &&
                  current?['intentId'] == intent['intentId'] &&
                  isForeground();
            },
          );
          if (handled) await clearIntent();
        } finally {
          subscription.close();
        }
        return;
      }
      // A just-queued outgoing request can still be in the local outbox
      // when its confirmation banner is tapped.
      var target = remoteOpen == null && session.isCaregiver
          ? session.targets
                .where(
                  (target) => session
                      .messages(target)
                      .any(
                        (message) =>
                            message['id'] == id &&
                            message['kind'] == 'lowTreatment' &&
                            message['senderUid'] == uid &&
                            message['operationSigned'] == true,
                      ),
                )
                .firstOrNull
          : null;
      Map<String, dynamic>? incomingTreatment;
      if (target == null) {
        var message = await runtime.db.message(scope, id);
        if (message == null) {
          final reader = session.chatReader;
          final config = session.config;
          if (reader == null || config == null || conversation is! String) {
            return;
          }
          final result = await reader.fetchMessageStates(
            uid: session.uid,
            familyId: config['familyId'] as String,
            ids: [id],
            policy: config['policy'] as Map,
            conversationId: conversation,
            config: config,
            allowRequest: () async =>
                mounted &&
                runtime.session == session &&
                session.enabled &&
                session.scope == scope &&
                FirebaseAuth.instance.currentUser?.uid == uid,
          );
          final rows = result['messages'] as List;
          if (rows.length == 1) {
            message = Map<String, dynamic>.from(rows.single as Map);
          }
        }
        if (!mounted || runtime.session != session || !session.enabled) return;
        final participants = message?['participants'] as Map?;
        final messageGeneration = message?['historyGeneration'] ?? 0;
        final validMessage =
            message?['id'] == id &&
            (conversation == null ||
                message?['conversationId'] == conversation) &&
            messageGeneration is int &&
            (remoteOpen != null || messageGeneration == generation) &&
            participants?[uid] == session.config?['epoch'] &&
            (message?['expiresAt'] == null ||
                (message!['expiresAt'] as int) > session.serverNow) &&
            await runtime.db.historyAllows(scope, messageGeneration);
        if (validMessage && session.isChild && message?['senderUid'] != uid) {
          if (message?['kind'] == 'lowTreatment' &&
              message?['treatment'] is Map) {
            incomingTreatment = message;
          } else if (message?['kind'] == 'familyRequest' &&
              message?['requestId'] is String &&
              session.config?['familyId'] is String) {
            final request = await ref
                .read(familyRequestDatabaseProvider)
                ?.read((
                  familyId: session.config!['familyId'] as String,
                  requestId: message!['requestId'] as String,
                ));
            if (!mounted ||
                runtime.session != session ||
                !session.enabled ||
                session.scope != scope ||
                FirebaseAuth.instance.currentUser?.uid != uid) {
              return;
            }
            final details = request?.details;
            if (details is TreatmentRequestDetails &&
                request!.recipient.uid == uid &&
                request.recipient.epoch == session.config?['epoch']) {
              incomingTreatment = {
                ...message!,
                'treatment': {
                  'foodName': details.foodName,
                  'quantity': details.quantity,
                  'unit': details.unit,
                  'carbs': details.carbohydrates,
                  'gramsPerUnit': details.gramsPerUnit,
                  'carbsPerUnit':
                      details.carbsPerUnit ??
                      details.carbohydrates / details.quantity,
                  'validUntil': request.expiresAt.millisecondsSinceEpoch,
                },
                if (request.status == FamilyRequestStatus.confirmed)
                  'treatmentResult': true,
                'treatmentRequestStatus': request.status,
              };
            }
          }
        }
        target = !validMessage
            ? null
            : message!['conversationId'] == 'family'
            ? 'family'
            : participants!.keys
                  .whereType<String>()
                  .where((id) => id != uid)
                  .singleOrNull;
      }
      if (target == null || (automatic && incomingTreatment == null)) {
        if (automatic) {
          _presentedTreatments.add(id);
          _routeAgain = true;
        }
        await clearIntent();
        return;
      }
      if (remoteOpen != null && !session.targets.contains(target)) {
        await session.synchronize(enqueueAgain: true);
        if (!mounted ||
            runtime.session != session ||
            !session.enabled ||
            session.scope != scope ||
            FirebaseAuth.instance.currentUser?.uid != uid) {
          return;
        }
        if (!session.targets.contains(target)) {
          await clearIntent();
          return;
        }
      }
      final navigator = ref.read(appRouterProvider).navigatorKey.currentState;
      if (navigator == null) {
        _retry?.cancel();
        _retry = Timer(const Duration(milliseconds: 250), _changed);
        return;
      }
      if (!automatic &&
          (remoteOpen != null ||
              jsonEncode(await runtime.db.metadata('chatOpen')) ==
                  jsonEncode(intent))) {
        await clearIntent();
      }
      if (mounted &&
          session.enabled &&
          runtime.session == session &&
          session.scope == scope &&
          FirebaseAuth.instance.currentUser?.uid == uid) {
        if (incomingTreatment case final message?) {
          final details = FamilyChatLowTreatmentViewModel.fromSnapshot(
            message['treatment'] as Map,
          );
          final authorization = familyTreatmentAuthorizationFromConfig(
            session.config ?? {},
          );
          bool isCurrent() =>
              mounted &&
              session.enabled &&
              runtime.session == session &&
              session.scope == scope &&
              FirebaseAuth.instance.currentUser?.uid == uid &&
              ref.read(permissionsProvider).canRecordLowTreatment;
          if (!isCurrent()) return;
          final cached =
              message['kind'] == 'familyRequest' ||
              await runtime.db.withChatGuard(guard, () async {
                    if (!isCurrent()) return false;
                    return runtime.db.saveMessage(
                      scope,
                      target!,
                      message,
                      serverNow: session.serverNow,
                    );
                  }) ==
                  true;
          if (!cached || !isCurrent()) return;
          final subscription = ref.listenManual(
            familyTreatmentExecutorProvider(session),
            (_, _) {},
          );
          try {
            final executor = subscription.read();
            final recorded = await executor.lookup(id);
            final lockedQuantity = await executor.lookupQuantity(id);
            if (!isCurrent() || !navigator.mounted) return;
            final strings = LanguageStrings.current;
            final sheetPresentation = familyChatTreatmentSheetPresentation(
              message: message,
              validUntil: details.validUntil,
              serverNow: session.serverNow,
              recordedMealId: recorded?.mealId,
              locallyAcknowledged: recorded?.acknowledged == true,
              lockedQuantity: lockedQuantity,
              authorized: authorization != null,
              strings: strings,
            );
            if (automatic &&
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed) {
              return;
            }
            if (_presentedTreatmentScope == scope) _presentedTreatments.add(id);
            if (automatic && sheetPresentation.unavailable != null) {
              _routeAgain = true;
              return;
            }
            final aaps = ref.read(lowTreatmentAapsControllerProvider);
            await showTreatmentAcceptanceSheet(
              navigator.context,
              request: details,
              presentationKey: (scope, id),
              initialQuantity: sheetPresentation.initialQuantity,
              quantityEditable: sheetPresentation.quantityEditable,
              unavailable: sheetPresentation.unavailable,
              isCurrent: isCurrent,
              feelFine:
                  message['kind'] == 'familyRequest' &&
                      message['treatmentRequestStatus'] ==
                          FamilyRequestStatus.pending
                  ? () async {
                      if (!isCurrent()) throw StateError('Family changed');
                      final database = ref.read(familyRequestDatabaseProvider);
                      if (database == null) {
                        throw StateError('Family database unavailable');
                      }
                      await database.closeTreatmentWithoutConsumption((
                        familyId: session.config!['familyId'] as String,
                        requestId: message['requestId'] as String,
                      ));
                      await snoozeAapsCarbsRequest();
                    }
                  : null,
              confirm: (quantity) async {
                await executor.confirm(
                  id,
                  actualQuantity: quantity,
                  acceptedAuthorization: authorization,
                  recoveryGuard: guard,
                  recoveryAdmitted: isCurrent,
                  onSaved: (mealId) async {
                    if (!isCurrent()) return;
                    try {
                      await aaps.open(mealId, strings);
                    } catch (error) {
                      Log.w(
                        'FamilyChatPush',
                        'AAPS handoff failed (${error.runtimeType})',
                      );
                    }
                  },
                );
                unawaited(session.synchronize().catchError((Object _) {}));
              },
            );
          } finally {
            subscription.close();
          }
          if (automatic) _routeAgain = true;
          return;
        }
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => FamilyChatPage(initialTarget: target),
            ),
          ),
        );
      }
    } catch (error) {
      Log.w(
        'FamilyChatPush',
        'Conversation routing failed (${error.runtimeType})',
      );
      if (mounted) {
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 3), _changed);
      }
    } finally {
      _routing = false;
      if (_routeAgain && mounted) {
        _routeAgain = false;
        scheduleMicrotask(() {
          unawaited(_drain());
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!localFamilyFirebaseEnabled &&
        supportsFamilyChat &&
        Firebase.apps.isNotEmpty &&
        _remoteOpens == null) {
      _remoteOpens = FirebaseMessaging.onMessageOpenedApp.listen(
        _handleRemoteOpen,
      );
      _remoteFamilyJoins = FirebaseMessaging.onMessage.listen(
        (message) => unawaited(_handleFamilyJoin(message, open: false)),
      );
      unawaited(_checkInitialRemoteOpen());
    }
    if (supportsFamilyChat && Firebase.apps.isNotEmpty) {
      ref.watch(familyChatNotificationsProvider);
      ref.watch(familyChatSettingsRuntimeProvider);
      if (!isCaregiverOnlyPlatform) {
        ref.watch(familyTreatmentRecoveryProvider);
        ref.watch(familyTreatmentConsumptionRecoveryProvider);
      }
      final runtime = ref.watch(familyChatRuntimeProvider);
      if (_runtime != runtime) {
        _runtime?.removeListener(_changed);
        _runtime = runtime;
        runtime.addListener(_changed);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_drain());
      });
    }
    return widget.child;
  }

  @override
  void dispose() {
    unawaited(_remoteOpens?.cancel());
    unawaited(_remoteFamilyJoins?.cancel());
    _runtime?.removeListener(_changed);
    _retry?.cancel();
    unawaited(_opens?.cancel());
    unawaited(_incoming?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
