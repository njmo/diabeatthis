import 'package:diabeatthis/common/app_mode/application_permissions.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/widgets/fab_action_option.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [320.0, 390.0]) {
    testWidgets(
      'caregiver has full meal tiles and two equal action tiles at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var photos = 0;
        var meals = 0;
        var activities = 0;
        var requests = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              permissionsProvider.overrideWithValue(
                ApplicationPermissions.caregiver,
              ),
            ],
            child: MaterialApp(
              locale: const Locale('pl'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                floatingActionButtonLocation:
                    FloatingActionButtonLocation.centerFloat,
                floatingActionButton: DashboardFAB(
                  submitMealPhoto: () => photos++,
                  submitMeal: () => meals++,
                  submitActivity: () => activities++,
                  requestLowTreatment: () => requests++,
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        final tiles = find.byType(FabActionOption);
        expect(tiles, findsNWidgets(4));
        final photo = tester.getRect(tiles.at(0));
        final meal = tester.getRect(tiles.at(1));
        final request = tester.getRect(tiles.at(2));
        final activity = tester.getRect(tiles.at(3));
        expect(find.text('Zaplanuj posiłek'), findsOneWidget);
        expect(find.text('Wyślij prośbę o dosłodzenie'), findsOneWidget);
        expect(find.text('Zarejestruj stres'), findsNothing);
        expect(find.text('Zjedz coś na szybko'), findsNothing);
        expect(photo.width, meal.width);
        expect(request.top, activity.top);
        expect(request.width, closeTo(activity.width, 0.01));
        expect(request.bottom, activity.bottom);
        expect(request.width * 2 + 8, closeTo(meal.width, 0.01));
        expect(meal.bottom, lessThan(request.top));
        for (var i = 0; i < 4; i++) {
          if (i > 0) {
            await tester.tap(find.byType(FloatingActionButton));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.byType(FabActionOption).at(i));
          await tester.pumpAndSettle();
          expect(find.byType(FabActionOption), findsNothing);
        }
        expect([photos, meals, activities, requests], [1, 1, 1, 1]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
