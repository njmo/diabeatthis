import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../core/domain/model/glucose.dart';
import '../../../core/firebase/initialize_family_firebase.dart';
import 'glucose_glance_scope.dart';
import 'glucose_signal_throttle.dart';

String glucoseSignalConsentKey(String uid) => 'glucose-glance-share-$uid';

/// The child sends an invalidation, never a reading or a measurement timestamp.
/// Sharing is separate from chat, mirror publication and medical actions.
final class GlucoseSignalPublisher {
  final _throttle = GlucoseSignalThrottle();

  void onReading(Glucose reading) {
    if (!_throttle.begin(reading, DateTime.now())) return;
    unawaited(_publish(reading.date));
  }

  Future<void> _publish(DateTime measuredAt) async {
    var sent = false;
    var attempted = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (deviceModeFromPreferences(prefs) != ApplicationDeviceMode.patient ||
          !prefs.getKeys().any(
            (key) =>
                key.startsWith('glucose-glance-share-') &&
                prefs.get(key) is String,
          )) {
        return;
      }
      if (Firebase.apps.isEmpty) {
        await initializeFamilyFirebase().timeout(const Duration(seconds: 15));
      }
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      bool allowed() =>
          FirebaseAuth.instance.currentUser?.uid == uid &&
          deviceModeFromPreferences(prefs) == ApplicationDeviceMode.patient &&
          prefs.get(glucoseSignalConsentKey(uid)) is String;
      if (!allowed()) return;
      final firestore = FirebaseFirestore.instance;
      final membership = await readGlanceMembership(
        firestore,
        uid,
      ).timeout(const Duration(seconds: 8));
      if (membership?.role != 'child') return;
      final familyId = membership!.familyId;
      await prefs.reload();
      if (!allowed() ||
          prefs.get(glucoseSignalConsentKey(uid)) != membership.epoch) {
        return;
      }
      attempted = true;
      await firestore
          .doc('families/$familyId/glucoseSignal/current')
          .set({'at': FieldValue.serverTimestamp()})
          .timeout(const Duration(seconds: 8));
      sent = true;
    } catch (_) {
      // Best effort; a missed invalidation must not affect patient collection.
    } finally {
      _throttle.finish(
        measuredAt,
        sent: sent,
        attemptedAt: attempted ? DateTime.now() : null,
      );
    }
  }
}

final glucoseSignalPublisher = GlucoseSignalPublisher();
