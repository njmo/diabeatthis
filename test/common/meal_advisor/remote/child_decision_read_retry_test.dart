import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences_provider.dart';
import 'package:diabeatthis/common/meal_advisor/remote/firestore_meal_decision_inbox.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_request.dart';
import 'package:diabeatthis/features/family_request/presentation/child_meal_decision_sheet.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _ChildInbox extends MealDecisionRemoteController {
  _ChildInbox(this.request);
  final Map<String, Object?> request;

  @override
  MealDecisionRemoteInbox build() => MealDecisionRemoteInbox(
    accountUid: 'child',
    requests: [MealDecisionRemoteRequest(request)],
  );

}
class _Reader implements MealDecisionInboxReader {
  _Reader(this.fetch);
  final Future<Map<String, dynamic>> Function(String) fetch;

  @override
  Future<Map<String, dynamic>> read(String uid) => fetch(uid);
}

void main() {
  testWidgets('child retries an unavailable SDK read and shows the same request answer', (
    tester,
  ) async {
    final id = 'a' * 32;
    final now = DateTime.now();
    final waiting = <String, Object?>{
      'id': id,
      'mealId': '1',
      'status': 'waiting',
      'createdAt': now.millisecondsSinceEpoch,
      'deadline': now.add(const Duration(minutes: 5)).millisecondsSinceEpoch,
    };
    final actions = <Object?>[];
    final reader = _Reader((uid) async {
      expect(uid, 'child');
      actions.add('fetch');
      if (actions.length == 1) {
        throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      }
      return {
        'requests': [
          {
            ...waiting,
            'status': 'answered',
            'response': {
              'caregiverName': 'Caregiver',
              'decision': {'type': 'eatThenInsulin'},
            },
          },
        ],
      };
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mealDecisionPreferencesProvider.overrideWithValue(
            const MealDecisionPreferences(method: MealDecisionMethod.caregiver),
          ),
          googleAccountProvider.overrideWith(
            (_) => Stream.value(const GoogleAccount(uid: 'child')),
          ),
          mealDecisionInboxReaderProvider.overrideWithValue(reader),
          mealDecisionRemoteControllerProvider.overrideWith(() => _ChildInbox(waiting)),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ChildMealDecisionSheet(
                    mealId: 1,
                    mealName: 'Lunch',
                    initialRequestId: id,
                  ),
                ),
                child: const Text('Open decision'),
              ),
            ),
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.text('Open decision')),
      listen: false,
    );
    final account = container.listen(googleAccountProvider, (_, _) {});
    addTearDown(account.close);
    await tester.pump();
    await tester.tap(find.text('Open decision'));
    await tester.pumpAndSettle();
    expect(actions, ['fetch']);
    expect(find.text('Accept'), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byIcon(Icons.close),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(actions, ['fetch', 'fetch']);
    expect(find.text('Accept'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(ChildMealDecisionSheet), findsNothing);
    expect(find.text('Open decision'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
