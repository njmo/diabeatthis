import 'package:diabeatthis/common/app_mode/application_permissions.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/widgets/meal_progress/active_meal_progress_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../helpers/localized_material_app.dart';

void main() {
  setUp(() => LanguageStrings.setSelectedLocale(const Locale('pl')));
  tearDown(() => LanguageStrings.setSelectedLocale(null));

  testWidgets('eating has explicit actions instead of a generic details menu', (
    tester,
  ) async {
    var additions = 0;
    var earlier = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: ProviderScope(
          overrides: [
            permissionsProvider.overrideWithValue(ApplicationPermissions.child),
          ],
          child: Scaffold(
            body: ActiveMealProgressCard(
              name: 'Lunch',
              status: 'Jedzenie',
              schedule: 'Dzisiaj',
              steps: const SizedBox.shrink(),
              actionLabel: 'Zjadłem teraz',
              onAction: () {},
              onInterrupt: () {},
              onEarlierFinished: () => earlier++,
              onAddFood: () => additions++,
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.text('Szczegóły i działania'), findsNothing);
    await tester.tap(find.text('Dodaj jedzenie'));
    await tester.tap(find.text('Zjadłem wcześniej'));
    expect(additions, 1);
    expect(earlier, 1);
  });

  testWidgets('waiting has one concrete calculator action without duplicates', (
    tester,
  ) async {
    var opens = 0;
    var confirmations = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: ProviderScope(
          overrides: [
            permissionsProvider.overrideWithValue(ApplicationPermissions.child),
          ],
          child: Scaffold(
            body: ActiveMealProgressCard(
              name: 'Lunch',
              status: 'Oczekiwanie na bolus',
              schedule: 'Dzisiaj',
              steps: const SizedBox.shrink(),
              actionLabel: 'Otwórz kalkulator',
              onAction: () => opens++,
              onActionLongPress: () => confirmations++,
              onInterrupt: () {},
            ),
          ),
        ),
      ),
    );
    expect(find.text('Szczegóły i działania'), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(FilledButton), findsOneWidget);
    await tester.tap(find.text('Otwórz kalkulator'));
    expect(opens, 1);
    expect(confirmations, 0);
    await tester.longPress(find.text('Otwórz kalkulator'));
    expect(opens, 1);
    expect(confirmations, 1);
  });

  testWidgets('caregiver sees progress and details without meal controls', (
    tester,
  ) async {
    var opened = false;
    var controlled = false;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: ProviderScope(
          overrides: [
            permissionsProvider.overrideWithValue(
              ApplicationPermissions.caregiver,
            ),
          ],
          child: Scaffold(
            body: ActiveMealProgressCard(
              name: 'Lunch',
              status: 'Jedzenie',
              schedule: 'Dzisiaj',
              steps: const Text('Postęp'),
              actionLabel: 'Zjadłem teraz',
              onAction: () => controlled = true,
              onInterrupt: () => controlled = true,
              onAddFood: () => controlled = true,
              onOpen: () => opened = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Postęp'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.text('Dodaj jedzenie'), findsNothing);
    await tester.tap(find.text('Lunch'));
    expect(opened, isTrue);
    expect(controlled, isFalse);
  });
}
