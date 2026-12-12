// Offline marketing screenshots of the real retrospective meal form.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:auto_route/auto_route.dart';
import 'package:clock/clock.dart';
import 'package:diabeatthis/app/router/app_router.dart';
import 'package:diabeatthis/app/router/guards/initial_configuration_guard.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_shell.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_draft_provider.dart';
import 'package:diabeatthis/features/meals/presentation/screens/add_meal_page.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/add_meal/meal_planned_time_field.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/add_meal/meal_timing_step.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_list.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/helpers/meal_flow_test_fixture.dart';
import '../../test/helpers/patient_application_mode.dart';
import 'capture_feature_screens_test.dart' show loadFonts;

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final language in ['pl', 'en']) {
    testWidgets('capture retrospective meal $language', (tester) async {
      final locale = Locale(language);
      final strings = lookupAppLocalizations(locale);
      LanguageStrings.setSelectedLocale(locale);
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await loadFonts(tester);

      final database = DatabaseImpl(NativeDatabase.memory());
      await tester.runAsync(
        () => database
            .into(database.meal)
            .insert(
              MealCompanion.insert(
                name: language == 'pl' ? 'Kanapki do szkoły' : 'Packed lunch',
                plannedAt: Value(
                  DateTime(2026, 10, 14, 10, 30).millisecondsSinceEpoch,
                ),
                status: const Value('summarized'),
              ),
            ),
      );
      final container = ProviderContainer(
        overrides: [
          patientApplicationModeOverride,
          databaseProvider.overrideWithValue(database),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await database.close();
      });
      final mealRoute = container.read(
        Provider(
          (ref) => AppRouter(
            InitialConfigurationGuard(ref),
          ).routes.firstWhere((route) => route.page.name == AddMealRoute.name),
        ),
      );
      final router = RootStackRouter.build(
        routes: [
          NamedRouteDef(
            name: 'PreviewHistory',
            path: '/',
            builder: (_, _) => DashboardShell(
              destination: 2,
              category: 0,
              onDestination: (_) {},
              onCategory: (_) {},
              actions: const DashboardFAB(),
              body: const MealList(),
            ),
          ),
          mealRoute,
        ],
      );
      addTearDown(router.dispose);
      final frame = GlobalKey();
      final mealTime = DateTime(2026, 10, 14, 14, 15);
      await withClock(Clock.fixed(DateTime(2026, 10, 14, 20)), () async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: applicationThemeData(
                textTheme: ThemeData(
                  fontFamily: 'Roboto',
                ).textTheme.apply(fontFamily: 'Roboto'),
              ),
              builder: (_, child) => RepaintBoundary(
                key: frame,
                child: ApplicationBackdrop(child: child!),
              ),
              routerConfig: router.config(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(strings.uiRecordAPastMeal));
        await tester.pumpAndSettle();
        final page = find.byType(AddMealPage);
        expect(
          ModalRoute.of(tester.element(page)),
          isA<ModalBottomSheetRoute>(),
        );
        expect(tester.getTopLeft(page).dy, greaterThan(40));
        container.read(mealDraftProvider.notifier).setMealIngredients([
          mealFlowIngredient(container),
        ]);
        await tester.pumpAndSettle();
        await tester.tap(find.text(strings.mealFlowNextTime));
        await tester.pumpAndSettle();

        final dateField = find.byType(MealPlannedTimeField);
        tester.state<FormFieldState<DateTime>>(dateField).didChange(mealTime);
        tester
            .widget<MealTimingStep>(find.byType(MealTimingStep))
            .onDateChanged(mealTime);
        await tester.pumpAndSettle();
        expect(find.text(strings.uiRecordAPastMeal), findsOneWidget);
        expect(find.textContaining('14:15').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.runAsync(() async {
          final boundary =
              frame.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await File(
            'hosting/public/screens/$language/meal-retrospective.png',
          ).writeAsBytes(data.buffer.asUint8List());
          image.dispose();
        });
      });
    }, skip: !enabled);
  }
}
