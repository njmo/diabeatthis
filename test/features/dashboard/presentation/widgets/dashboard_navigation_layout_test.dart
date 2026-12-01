import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/widgets/carbohydrate_icon.dart';
import 'package:diabeatthis/common/widgets/nutrition_metric_tile.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_bottom_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (width, scale, sideInset) in [
    (390.0, 1.0, 0.0),
    (320.0, 2.0, 30.0),
    (700.0, 1.0, 54.0),
  ]) {
    testWidgets(
      'navigation keeps the center gap and aligned icons at width $width, scale $scale',
      (tester) async {
        tester.view.physicalSize = Size(width, 420);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var selected = 0;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 420),
                textScaler: TextScaler.linear(scale),
                padding: EdgeInsets.only(left: sideInset),
              ),
              child: StatefulBuilder(
                builder: (context, setState) => Scaffold(
                  bottomNavigationBar: DashboardBottomBar(
                    selectedIndex: selected,
                    onSelected: (index) => setState(() => selected = index),
                  ),
                  floatingActionButtonLocation:
                      FloatingActionButtonLocation.centerDocked,
                  floatingActionButton: FloatingActionButton(onPressed: () {}),
                ),
              ),
            ),
          ),
        );
        final tabs = [
          'Home',
          'Day',
          'History',
          'Catalog',
        ].map(find.byTooltip).toList();
        final icons = tabs
            .map((tab) => find.descendant(of: tab, matching: find.byType(Icon)))
            .toList();
        final iconY = tester.getCenter(icons.first).dy;
        final fabCenter = tester.getCenter(find.byType(FloatingActionButton));
        for (var index = 0; index < tabs.length; index++) {
          await tester.tap(tabs[index]);
          await tester.pump();
          expect(selected, index);
          final positions = tabs.map(tester.getRect).toList();
          expect(
            (positions[1].right + positions[2].left) / 2,
            closeTo(fabCenter.dx, 0.1),
          );
          expect(positions[1].right, lessThan(positions[2].left));
          for (final icon in icons) {
            expect(tester.getCenter(icon).dy, closeTo(iconY, 0.1));
          }
        }
        if (width == 700) {
          final label = find.text('Catalog');
          expect(label, findsOneWidget);
          expect(
            tester.getRect(label).left,
            greaterThan(tester.getRect(icons.last).right),
          );
          expect(tester.getCenter(label).dy, closeTo(iconY, 0.1));
        }
        if (scale == 2) expect(find.text('Catalog'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'home, day, history and catalog remain reachable beside the center add button',
    (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            bottomNavigationBar: DashboardBottomBar(
              selectedIndex: 0,
              onSelected: (index) => selected = index,
            ),
            floatingActionButtonLocation:
                FloatingActionButtonLocation.centerDocked,
            floatingActionButton: FloatingActionButton(
              onPressed: () {},
              child: const Icon(Icons.add),
            ),
          ),
        ),
      );
      for (final (label, index) in [
        ('Start', 0),
        ('Dzień', 1),
        ('Historia', 2),
        ('Katalog', 3),
      ]) {
        await tester.tap(find.byTooltip(label));
        expect(selected, index);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'active insulin and carbohydrate labels fit narrow screens with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(20),
                child: Row(
                  children: [
                    Expanded(
                      child: NutritionMetricTile(
                        label: 'IOB',
                        iconSize: 30,
                        iconSpacing: 16,
                        value: '12.34 U',
                        icon: Icons.water_drop_outlined,
                      ),
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: NutritionMetricTile(
                        label: 'COB',
                        iconSize: 30,
                        iconSpacing: 16,
                        value: '123.45 g',
                        leading: CarbohydrateIcon(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('12.34 U'), findsOneWidget);
      expect(find.text('123.45 g'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
