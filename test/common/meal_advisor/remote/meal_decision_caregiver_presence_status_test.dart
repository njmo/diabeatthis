import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/meal_decision_caregiver_roster.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_request.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final present in [null, false, true]) {
    testWidgets('claimed caregiver presence icon: present=$present', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: MealDecisionCaregiverStatus(
              request: MealDecisionRemoteRequest({
                'requestStorage': 'sdk',
                'claimedByUid': 'parent',
                if (present != null)
                  'presentUntil': present
                      ? DateTime.now()
                            .add(const Duration(minutes: 1))
                            .millisecondsSinceEpoch
                      : 0,
              }),
              member: const {'uid': 'parent', 'displayName': 'Alex'},
            ),
          ),
        ),
      );
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(
        icon.icon,
        present == false
            ? Icons.warning_amber_rounded
            : Icons.check_circle_outline,
      );
      expect(
        icon.color,
        present == false ? Colors.amber.shade600 : Colors.green.shade400,
      );
    });
  }
}
