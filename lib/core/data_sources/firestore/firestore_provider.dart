import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../firebase/family_mirror_firebase_config.dart';

final firestoreProvider = Provider<FirebaseFirestore?>(
  (ref) => Firebase.apps.isEmpty ? null : FirebaseFirestore.instance,
);

bool usesTypedFamilyFirestore(FirebaseFirestore firestore) {
  final settings = firestore.settings;
  return allowsConfiguredFamilyFirestore(
    projectId: firestore.app.options.projectId,
    publisherEpoch: familyMirrorPublisherEpoch,
    cutoverProject: familyMirrorCutoverProject,
    host: settings.host,
    sslEnabled: settings.sslEnabled,
  );
}
