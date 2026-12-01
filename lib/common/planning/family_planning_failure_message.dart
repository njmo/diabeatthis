import 'package:firebase_core/firebase_core.dart';

import '../backend/authenticated_callable_transport.dart';
import '../l10n/language.dart';

String familyPlanningFailureMessage(AppLocalizations language, Object error) {
  final code = switch (error) {
    CallableFailure() => error.rejectionCode ?? error.code,
    FirebaseException(plugin: 'cloud_firestore') => error.code,
    _ => null,
  };
  return switch (code) {
    'unauthenticated' => language.familyGoogleRequired,
    'permission-denied' => language.familyOperationFailed,
    'failed-precondition' => language.familyPlanNotReady,
    _ => language.familyPlanFailed,
  };
}
