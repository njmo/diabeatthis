import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/firestore_provider.dart';
import '../app_mode/application_device_mode.dart';

final familyLocalFirestoreProvider = Provider<FirebaseFirestore?>(
  (ref) => ref.watch(firestoreProvider),
);

final familyRemoteFirestoreProvider = Provider<FirebaseFirestore?>(
  (ref) => ref.watch(firestoreProvider),
);

/// Family communication stays available independently of mirror consent.
final familyFirestoreProvider = Provider<FirebaseFirestore?>((ref) {
  return switch (ref.watch(applicationDeviceModeProvider).asData?.value) {
    ApplicationDeviceMode.caregiver => ref.watch(familyLocalFirestoreProvider),
    ApplicationDeviceMode.patient => ref.watch(familyRemoteFirestoreProvider),
    null => null,
  };
});
