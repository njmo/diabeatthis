import 'package:diabeatthis/common/l10n/generated/app_localizations_pl.dart';
import 'package:diabeatthis/common/planning/family_planning_failure_message.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Firestore authentication refusal prompts Google sign-in', () {
    final language = AppLocalizationsPl();
    final error = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'unauthenticated',
    );

    expect(
      familyPlanningFailureMessage(language, error),
      language.familyGoogleRequired,
    );
  });
}
