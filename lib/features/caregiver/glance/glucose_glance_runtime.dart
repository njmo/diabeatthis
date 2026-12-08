import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data_sources/nightscout/nightscout_connection_fingerprint.dart';
import '../../../core/data_sources/nightscout/nightscout_storage_keys.dart';
import 'caregiver_glucose_fetcher.dart';
import 'glucose_activity_signal_lease.dart';
import 'glucose_glance_platform.dart';
import 'glucose_glance_scope.dart';
import 'scoped_glucose_refresh.dart';

const glucoseGlanceScopeKey = 'glucose-glance-subscription';

String? glucoseGlanceScopeOwner(String? scope) {
  if (scope == null) return null;
  try {
    final binding = jsonDecode(scope.split('|').first);
    if (binding is List && binding.length == 4 && binding.first is String) {
      return binding.first as String;
    }
  } catch (_) {
    // Malformed local state is never a valid subscription.
  }
  return null;
}

String encodeGlanceBinding(
  String uid,
  String familyId,
  String epoch,
  String url,
  String token,
) => jsonEncode([
  uid,
  familyId,
  epoch,
  nightscoutConnectionFingerprint(url, token),
]);

/// Never uses patient runtime or sends any glucose to the backend.
Future<void> refreshGlucoseGlance({
  bool fromSignal = false,
  Future<void> Function(String scope)? onPublished,
}) async {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS) ||
      (defaultTargetPlatform == TargetPlatform.iOS &&
          fromSignal &&
          !appleLiveActivitySignalClientEnabled) ||
      Firebase.apps.isEmpty) {
    return;
  }
  final prefs = await SharedPreferences.getInstance();
  final platform = const GlucoseGlancePlatform();
  await prefs.reload();
  final scope = prefs.getString(glucoseGlanceScopeKey);
  if (scope == null) return;
  final appleSignal = defaultTargetPlatform == TargetPlatform.iOS && fromSignal;
  final activityLease = appleSignal
      ? AppleActivitySignalLease.parse(
          prefs.getString(appleActivitySignalLeaseKey),
        )
      : null;
  Future<bool> activityLeaseValid() async {
    if (!appleSignal) return true;
    return activityLease != null &&
        activityLease.encode() ==
            prefs.getString(appleActivitySignalLeaseKey) &&
        activityLease.valid(scope, DateTime.now().millisecondsSinceEpoch) &&
        activityLease.session.matches(
          await platform.liveActivitySession(scope),
        );
  }

  if (!await activityLeaseValid()) return;
  if (defaultTargetPlatform == TargetPlatform.iOS &&
      !await platform.available()) {
    return;
  }
  final uid = FirebaseAuth.instance.currentUser?.uid;
  final url = prefs.getString(nightscoutUrlKey) ?? '';
  final token = prefs.getString(nightscoutTokenKey) ?? '';
  bool locallyAllowed() =>
      uid != null &&
      FirebaseAuth.instance.currentUser?.uid == uid &&
      glucoseGlanceScopeOwner(scope) == uid &&
      prefs.getString(glucoseGlanceScopeKey) == scope &&
      (prefs.getString(nightscoutUrlKey) ?? '') == url &&
      (prefs.getString(nightscoutTokenKey) ?? '') == token &&
      deviceModeFromPreferences(prefs) == ApplicationDeviceMode.caregiver &&
      hasInitialConfiguration(prefs);
  Future<void> invalidate() async {
    await platform.clear(scope);
    await prefs.reload();
    // Never erase a newer opt-in generation.
    if (prefs.getString(glucoseGlanceScopeKey) == scope &&
        uid != null &&
        FirebaseAuth.instance.currentUser?.uid == uid) {
      final owner = glucoseGlanceScopeOwner(scope);
      if (owner != null && defaultTargetPlatform == TargetPlatform.android) {
        await prefs.setBool('glucose-glance-revoke-pending-$owner', true);
      }
      await prefs.remove(glucoseGlanceScopeKey);
    }
  }

  try {
    if (!locallyAllowed()) {
      await invalidate();
      return;
    }
    final firestore = FirebaseFirestore.instance;
    Future<bool> authorized() async {
      await prefs.reload();
      if (!locallyAllowed()) return false;
      if (!await activityLeaseValid()) return false;
      final member = await readGlanceMembership(firestore, uid!);
      return member?.role == 'managingCaregiver' &&
          scope.split('|').first ==
              encodeGlanceBinding(
                uid,
                member!.familyId,
                member.epoch,
                url,
                token,
              ) &&
          await glucoseSharingAllowed(firestore, member.familyId);
    }

    await runScopedGlucoseRefresh(
      authorized: () => authorized().timeout(const Duration(seconds: 8)),
      stillLocal: () async {
        await prefs.reload();
        return locallyAllowed() && await activityLeaseValid();
      },
      fetch: () => CaregiverGlucoseFetcher(
        http.Client.new,
      ).fetch(url: url, token: token, now: DateTime.now),
      publish: (reading) async {
        final accepted = await platform.publish(
          scope,
          reading,
          activitySignal: activityLease?.session,
        );
        if (accepted && onPublished != null) {
          await prefs.reload();
          if (locallyAllowed()) await onPublished(scope);
        }
        return accepted;
      },
      retryDelay: fromSignal && !appleSignal
          ? () => Future<void>.delayed(const Duration(seconds: 12))
          : null,
      clear: () async {
        if (!await activityLeaseValid()) return;
        await invalidate();
      },
    );
  } catch (error) {
    // No credentials, account IDs or health information in diagnostics.
    // A denied admission must not leave a presentation authorized.
    if (error is FirebaseException && error.code == 'permission-denied') {
      await invalidate();
    }
    // Otherwise the old sample retains its original measurement timestamp.
  }
}
