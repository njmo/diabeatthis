import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/widgets/fab_action_option.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_activation_guard_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../helpers/localized_material_app.dart';

void main() {
  testWidgets('disables quick meal action while another meal is active', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          applicationDeviceModeProvider.overrideWith(
            (ref) async => ApplicationDeviceMode.patient,
          ),
          anyMealBlockingActivationProvider.overrideWith(
            (ref) => Stream.value(
              const Meal(id: 1, name: 'Aktywny', status: 'waiting-for-bolus'),
            ),
          ),
        ],
        child: localizedMaterialApp(
          home: const Scaffold(floatingActionButton: DashboardFAB()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    expect(find.text('Zjedz coś na szybko'), findsOneWidget);

    await tester.tap(find.text('Zjedz coś na szybko'));
    await tester.pumpAndSettle();

    expect(find.text('Wyszukaj składnik'), findsNothing);
  });
  for (final width in [320.0, 390.0]) {
    testWidgets('patient menu fits four actions in two rows at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            applicationDeviceModeProvider.overrideWith(
              (ref) async => ApplicationDeviceMode.patient,
            ),
            anyMealBlockingActivationProvider.overrideWith(
              (ref) => Stream.value(null),
            ),
          ],
          child: localizedMaterialApp(
            home: const Scaffold(floatingActionButton: DashboardFAB()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      final tiles = find.byWidgetPredicate(
        (widget) =>
            widget is FabActionOption && widget.tile && !widget.horizontal,
      );
      expect(tiles, findsNWidgets(4));
      final first = tester.getRect(tiles.at(0));
      final second = tester.getRect(tiles.at(1));
      final third = tester.getRect(tiles.at(2));
      final fourth = tester.getRect(tiles.at(3));
      expect(second.width, closeTo(first.width, 0.01));
      expect(third.width, closeTo(first.width, 0.01));
      expect(fourth.width, closeTo(first.width, 0.01));
      expect(second.top, closeTo(first.top, 0.01));
      expect(fourth.top, closeTo(third.top, 0.01));
      expect(third.top, greaterThan(first.bottom));
      expect(third.left, closeTo(first.left, 0.01));
      expect(fourth.left, closeTo(second.left, 0.01));
      expect(tester.takeException(), isNull);
    });
  }
}
