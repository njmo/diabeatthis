import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../core/firebase/initialize_family_firebase.dart';
import '../../features/caregiver/glance/glucose_glance_runtime.dart';
import '../../features/family_chat/notifications/family_chat_push.dart';
import '../meal_advisor/notifications/meal_decision_push.dart';

@pragma('vm:entry-point')
Future<void> familyFirebaseBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kDebugMode &&
      message.data.length == 1 &&
      message.data['requestId'] is String) {
    debugPrint('MealDecisionPush Flutter background handler started');
  }
  await routeFamilyFirebaseMessage(message);
}

/// Apple chat and meal alerts are presented by the OS. The optional silent
/// glucose callback must not start any of their Android-specific handlers.
@pragma('vm:entry-point')
Future<void> appleGlucoseSignalBackgroundHandler(RemoteMessage message) async {
  if (message.data.length != 1 || message.data['type'] != 'glucose_available')
    return;
  WidgetsFlutterBinding.ensureInitialized();
  await routeFamilyFirebaseMessage(message);
}

Future<void> routeFamilyFirebaseMessage(
  RemoteMessage message, {
  Future<void> Function()? initialize,
  Future<void> Function(RemoteMessage)? chat,
  Future<void> Function(RemoteMessage)? meal,
  Future<void> Function()? glucose,
}) async {
  if (message.data['type'] == 'familyChat') {
    await (chat ?? showFamilyChatPush)(message);
    return;
  }
  if (initialize != null) {
    await initialize();
  } else if (Firebase.apps.isEmpty) {
    await initializeFamilyFirebase();
  }
  if (message.data['type'] == 'glucose_available') {
    if (message.data.length == 1) {
      await (glucose ?? () => refreshGlucoseGlance(fromSignal: true))();
    }
    return;
  }
  if (meal != null) {
    await meal(message);
  } else if (defaultTargetPlatform == TargetPlatform.android) {
    await showMealDecisionPush(message);
  }
}
