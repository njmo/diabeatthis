import 'package:firebase_core/firebase_core.dart';

import '../../firebase_options.dart';
import 'firebase_app_check_provider.dart';
import 'local_family_firebase.dart';

Future<void>? _localInitialization;

Future<void> initializeFamilyFirebase() async {
  if (localFamilyFirebaseRequested) {
    if (!localFamilyFirebaseEnabled) {
      throw StateError(
        'Local Firebase is only supported in Android debug builds.',
      );
    }
    await (_localInitialization ??= _initializeLocal());
    return;
  }
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
  if (Firebase.app().options.projectId == localFamilyFirebaseProject) {
    throw StateError(
      'The local Firebase build requires LOCAL_FAMILY_FIREBASE.',
    );
  }
  await activateFamilyAppCheck();
}

Future<void> _initializeLocal() async {
  final app = Firebase.apps.isEmpty
      ? await Firebase.initializeApp()
      : Firebase.app();
  await configureLocalFamilyFirebase(app);
}
