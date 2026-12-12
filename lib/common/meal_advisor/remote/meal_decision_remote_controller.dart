import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers/app_lifecycle_state_provider.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data/provider/shared_prefs_provider.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../../features/family_request/data/family_decision_sdk_gateway.dart';
import '../../../features/family_request/domain/family_request.dart';
import '../../app_mode/application_device_mode.dart';
import '../../auth/google_authentication_providers.dart';
import '../../backend/authenticated_callable_transport.dart';
import '../../family/family_providers.dart';
import '../meal_decision_eligibility.dart';
import '../meal_decision_preferences_provider.dart';
import 'create_sdk_meal_decision.dart';
import 'firestore_meal_decision_inbox.dart';
import 'meal_decision_edit_lock.dart';
import 'meal_decision_remote_request.dart';
import '../../privacy/data_consent.dart';

class MealDecisionRemoteInbox {
  const MealDecisionRemoteInbox({
    this.requests = const [],
    this.loading = false,
    this.failed = false,
    this.retryableReadFailure = false,
    this.accountUid,
    this.authoritative = false,
    this.caregiverAvailable,
  });
  final List<MealDecisionRemoteRequest> requests;
  final bool loading, failed;
  final bool retryableReadFailure;
  final String? accountUid;

  /// True only after a successful server fetch for [accountUid].
  final bool authoritative;
  final bool? caregiverAvailable;

  bool canResolveNotificationFor(String? uid) =>
      uid != null && accountUid == uid && authoritative && !loading && !failed;
  MealDecisionRemoteRequest? byId(String id) =>
      requests.where((r) => r.id == id).firstOrNull;
  MealDecisionRemoteRequest? forMeal(int mealId) =>
      requests.where((r) => r.mealId == mealId && r.pending).firstOrNull;
  MealDecisionRemoteRequest? latestForMeal(int mealId) {
    final matches = requests.where((r) => r.mealId == mealId).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return matches.firstOrNull;
  }
}

final mealDecisionRemoteControllerProvider =
    NotifierProvider<MealDecisionRemoteController, MealDecisionRemoteInbox>(
      MealDecisionRemoteController.new,
    );

class MealDecisionRemoteController extends Notifier<MealDecisionRemoteInbox> {
  int generation = 0;
  bool again = false;
  Future<void>? pendingRefresh;
  bool backgroundEnabled = true;
  final _sdkRows = <String, Map<String, dynamic>>{};
  FamilyDecisionSdkGateway get _sdk =>
      ref.read(familyDecisionSdkGatewayProvider) ??
      (throw StateError('Family Firestore is unavailable'));

  @override
  MealDecisionRemoteInbox build() {
    backgroundEnabled = false;
    _sdkRows.clear();
    final gateway = ref.watch(familyDecisionSdkGatewayProvider);
    if (gateway == null) {
      return const MealDecisionRemoteInbox();
    }
    final configured =
        ref.watch(initialConfigurationDoneProvider).asData?.value == true;
    final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
    final mode = ref.watch(applicationDeviceModeProvider).asData?.value;
    final preferencesReady = ref.watch(sharedPrefsProvider).asData != null;
    final preferences = ref.watch(mealDecisionPreferencesProvider);
    final paired = configured && uid != null && mode != null && preferencesReady
        ? ref.watch(
            secureFamilyStatusProvider(uid).select(
              (value) => mealDecisionFamilyPaired(mode, value.asData?.value),
            ),
          )
        : false;
    final enabled = mode != null && mealDecisionEnabled(mode, preferences);
    backgroundEnabled = configured && uid != null && paired && enabled;
    final version = ++generation;
    var active = true;
    StreamSubscription<List<FamilyRequest>>? sdkSubscription;
    Timer? initializationRetry;
    ref.onDispose(() {
      active = false;
      sdkSubscription?.cancel();
      initializationRetry?.cancel();
    });
    if (!configured ||
        uid == null ||
        mode == null ||
        !preferencesReady ||
        !paired) {
      return const MealDecisionRemoteInbox();
    }
    late Future<void> Function() connect;
    var connectGeneration = 0;
    bool isForeground() =>
        ref.read(appLifecycleProvider) == AppLifecycleState.resumed;
    bool isCurrentAttempt(int attempt) =>
        active &&
        generation == version &&
        attempt == connectGeneration &&
        isForeground();
    void disconnectWatch() {
      connectGeneration++;
      initializationRetry?.cancel();
      initializationRetry = null;
      final sub = sdkSubscription;
      sdkSubscription = null;
      if (sub != null) unawaited(sub.cancel());
    }

    void retryInitialization(int attempt) {
      if (!isCurrentAttempt(attempt)) return;
      initializationRetry?.cancel();
      initializationRetry = null;
      initializationRetry = Timer(const Duration(seconds: 10), () {
        initializationRetry = null;
        if (!isCurrentAttempt(attempt)) return;
        unawaited(connect());
      });
    }

    connect = () async {
      final attempt = ++connectGeneration;
      initializationRetry?.cancel();
      initializationRetry = null;
      try {
        if (!isCurrentAttempt(attempt)) return;
        if (mode == ApplicationDeviceMode.caregiver) {
          await gateway.configure(uid, enabled);
        }
        if (!isCurrentAttempt(attempt)) return;
        if (!enabled) {
          state = MealDecisionRemoteInbox(accountUid: uid);
          return;
        }
        await refresh();
        if (!isCurrentAttempt(attempt)) return;
        final previous = sdkSubscription;
        sdkSubscription = null;
        if (previous != null) await previous.cancel();
        if (!isCurrentAttempt(attempt)) return;
        final scope = await gateway.scope(uid);
        if (!isCurrentAttempt(attempt) || scope == null) {
          return;
        }
        sdkSubscription = gateway
            .watch(
              scope.familyId,
              scope.member,
              child: mode == ApplicationDeviceMode.patient,
            )
            .listen((requests) {
              if (!isCurrentAttempt(attempt)) return;
              _sdkRows
                ..clear()
                ..addEntries(
                  requests.map(
                    (request) => MapEntry(
                      request.address.requestId,
                      gateway.project(request),
                    ),
                  ),
                );
              unawaited(refresh());
            }, onError: (Object _) => retryInitialization(attempt));
      } catch (error) {
        if (isCurrentAttempt(attempt)) {
          state = MealDecisionRemoteInbox(
            accountUid: uid,
            requests: mealDecisionAccessDenied(error)
                ? const []
                : state.requests,
            failed: true,
          );
          retryInitialization(attempt);
        }
      }
    };
    ref.listen(appLifecycleProvider, (_, lifecycle) {
      if (!active || generation != version) return;
      if (lifecycle == AppLifecycleState.resumed) {
        if (sdkSubscription == null && initializationRetry == null) {
          unawaited(connect());
        }
      } else {
        disconnectWatch();
      }
    });
    if (isForeground()) Future.microtask(connect);
    return MealDecisionRemoteInbox(loading: enabled);
  }

  Future<Map<String, dynamic>> execute(
    String action,
    Map<String, Object?> values, {
    bool refresh = true,
  }) async {
    final uid = ref.read(googleAccountProvider).asData?.value?.uid;
    if (uid == null) throw StateError('Google authentication is required');
    final gateway = _sdk;
    final version = generation;
    final requestId = values['requestId'];
    var sdkRow = requestId is String ? _sdkRows[requestId] : null;
    if (sdkRow == null && requestId is String && action != 'create') {
      final stored = await gateway.find(uid, requestId);
      if (stored != null) sdkRow = gateway.project(stored);
    }
    if (!ref.mounted || version != generation || gateway.currentUid() != uid) {
      throw StateError('Family decision session changed');
    }
    final Map<String, dynamic> result;
    if (sdkRow != null && action != 'create') {
      result = await gateway.execute(
        (
          familyId: sdkRow['familyId'] as String,
          requestId: requestId as String,
        ),
        action,
        values,
        uid,
      );
      if (result['requestStorage'] == 'sdk' &&
          ref.mounted &&
          version == generation &&
          ref.read(googleAccountProvider).asData?.value?.uid == uid) {
        _sdkRows[requestId] = result;
      }
    } else if (action == 'create') {
      result = await _create(uid, values, gateway, version);
    } else {
      throw const CallableFailure('not-found');
    }
    if (refresh &&
        ref.mounted &&
        version == generation &&
        ref.read(googleAccountProvider).asData?.value?.uid == uid) {
      await this.refresh();
    }
    return result;
  }

  Future<Map<String, dynamic>> _create(
    String uid,
    Map<String, Object?> values,
    FamilyDecisionSdkGateway gateway,
    int version,
  ) async {
    final db = ref.read(databaseProvider);
    final mealId = int.parse('${values['mealId']}');
    final requestId = values['requestId'] as String;
    final sourceId = values['sourceId'] as String;
    final activeForMeal = _sdkRows.values
        .where(
          (row) =>
              row['ownerUid'] == uid &&
              row['sourceId'] == sourceId &&
              row['mealId'].toString() == mealId.toString() &&
              MealDecisionRemoteRequest(row).pending,
        )
        .firstOrNull;
    if (activeForMeal != null) {
      return MealDecisionEditLock(
        db,
      ).create(mealId, requestId, () async => activeForMeal);
    }
    final row = await createSdkMealDecision(
      db: db,
      gateway: gateway,
      uid: uid,
      values: values,
      // Asking a caregiver shares the meal with the family: only with consent.
      allowRequest: () async =>
          ref.mounted &&
          version == generation &&
          gateway.currentUid() == uid &&
          await DataConsentStore.instance.has(
            DataConsentScope.family,
            subject: uid,
            fresh: true,
          ),
    );
    if (row == null) {
      throw const MealDecisionCreationRejected('No eligible caregiver');
    }
    if (ref.mounted && version == generation && gateway.currentUid() == uid) {
      _sdkRows[row['requestId'] as String] = row;
    }
    return row;
  }

  Future<MealDecisionRemoteRequest?> resolveRequest(String requestId) async {
    final known = state.byId(requestId);
    final gateway = ref.read(familyDecisionSdkGatewayProvider);
    if (known != null || gateway == null) return known;
    final uid = ref.read(googleAccountProvider).asData?.value?.uid;
    if (uid == null) return null;
    final version = generation;
    final request = await gateway.find(uid, requestId);
    if (!ref.mounted || generation != version || request == null) return null;
    final row = gateway.project(request);
    _sdkRows[requestId] = row;
    return MealDecisionRemoteRequest(row);
  }

  Future<void> refresh() {
    if (!backgroundEnabled) return Future.value();
    again = true;
    if (pendingRefresh != null) return pendingRefresh!;
    final completion = Completer<void>();
    pendingRefresh = completion.future;
    Future<void> drain() async {
      try {
        while (again && ref.mounted) {
          again = false;
          final version = generation;
          final uid = ref.read(googleAccountProvider).asData?.value?.uid;
          try {
            if (uid == null) {
              throw StateError('Google authentication is required');
            }
            final reader = ref.read(mealDecisionInboxReaderProvider);
            final response = await reader.read(uid);
            if (!ref.mounted || version != generation) continue;
            final inboxRows = response['requests'];
            if (inboxRows is! List) {
              throw const FormatException('Missing meal decision inbox');
            }
            final roster = reader is FirestoreMealDecisionInbox
                ? await reader.sdk.caregivers(uid)
                : response['caregivers'] as List?;
            if (!ref.mounted || version != generation) continue;
            Map<String, dynamic> withCaregivers(Map<String, dynamic> row) {
              if (roster == null) return row;
              final byUid = {
                for (final member in roster.whereType<Map>())
                  member['uid']: member,
              };
              return {
                ...row,
                'claimedByName': byUid[row['claimedByUid']]?['displayName'],
                'members': [
                  for (final member
                      in (row['members'] as List).whereType<Map>())
                    {
                      ...member,
                      'displayName':
                          byUid[member['uid']]?['displayName'] ?? member['uid'],
                      'enabled': byUid[member['uid']]?['enabled'] == true,
                    },
                ],
              };
            }

            final rows =
                [
                  ...inboxRows.whereType<Map<String, dynamic>>().map(
                    withCaregivers,
                  ),
                ]..sort(
                  (a, b) => (b['createdAt'] as int? ?? 0).compareTo(
                    a['createdAt'] as int? ?? 0,
                  ),
                );
            if (ref.read(applicationDeviceModeProvider).asData?.value ==
                ApplicationDeviceMode.patient) {
              final db = ref.read(databaseProvider);
              final lock = MealDecisionEditLock(db);
              for (final row in rows.whereType<Map<String, dynamic>>()) {
                final mealId = int.tryParse('${row['mealId']}');
                if (row['ownerUid'] == uid && mealId != null) {
                  await lock.observe(mealId, row, existingOnly: true);
                }
              }
              if (!ref.mounted || version != generation) continue;
            }
            state = MealDecisionRemoteInbox(
              accountUid: uid,
              authoritative: true,
              caregiverAvailable: switch (roster) {
                final List roster => roster.whereType<Map>().any(
                  (caregiver) => caregiver['enabled'] == true,
                ),
                _ => null,
              },
              requests: [
                for (final r in rows)
                  MealDecisionRemoteRequest(
                    Map<String, dynamic>.from(r as Map),
                  ),
              ],
            );
          } catch (error) {
            if (ref.mounted && version == generation) {
              state = MealDecisionRemoteInbox(
                accountUid: uid,
                requests: mealDecisionAccessDenied(error)
                    ? const []
                    : state.requests,
                failed: true,
                retryableReadFailure:
                    error is FirebaseException &&
                    const {
                      'unavailable',
                      'internal',
                      'deadline-exceeded',
                    }.contains(error.code),
              );
            }
          }
        }
      } finally {
        pendingRefresh = null;
        completion.complete();
      }
    }

    unawaited(drain());
    return completion.future;
  }
}

bool mealDecisionAccessDenied(Object error) => error is CallableFailure
    ? error.code == 'unauthenticated' ||
          const {
            'permission-denied',
            'unauthenticated',
          }.contains(error.rejectionCode)
    : error is FirebaseException &&
          const {'permission-denied', 'unauthenticated'}.contains(error.code);
