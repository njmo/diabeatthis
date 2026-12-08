import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

const localFamilyFirebaseRequested = bool.fromEnvironment(
  'LOCAL_FAMILY_FIREBASE',
);
const localFamilyFirebaseProject = 'demo-diabeatthis-family';
const localFamilyFirebaseHost = '10.0.2.2';
const localFamilyFirestorePort = 8087;
const localFamilyAuthPort = 9099;

bool get localFamilyFirebaseEnabled =>
    kDebugMode &&
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.android &&
    localFamilyFirebaseRequested;

Future<void> configureLocalFamilyFirebase(FirebaseApp app) async {
  if (!localFamilyFirebaseEnabled ||
      app.options.projectId != localFamilyFirebaseProject) {
    throw StateError(
      'Local Firebase requires the isolated Android debug build.',
    );
  }
  await FirebaseAuth.instanceFor(
    app: app,
  ).useAuthEmulator(localFamilyFirebaseHost, localFamilyAuthPort);
  FirebaseFirestore.instanceFor(
    app: app,
  ).useFirestoreEmulator(localFamilyFirebaseHost, localFamilyFirestorePort);
}
