// Offline marketing screenshots. No account, real Nightscout, or user database.
// Run: flutter test tool/hosting/capture_screens_test.dart --dart-define=LANDING_CAPTURE=true
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:diabeatthis/common/platform/network_connection_provider.dart';
import 'package:diabeatthis/core/notifications/in_app/in_app_notification_center.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_local_store_provider.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family_sync/family_meal_history_reader.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/family_planning_view.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planning_page.dart';
import 'package:diabeatthis/common/family_sync/presentation/models/family_meal_details.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_shell.dart';
import 'package:diabeatthis/common/presentation/details/meal_preview_controller.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_nightscout_snapshot.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_refresh_state.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_visible_state_provider.dart';
import 'package:diabeatthis/features/caregiver/presentation/widgets/caregiver_day_view.dart';
import 'package:diabeatthis/features/caregiver/presentation/widgets/caregiver_nightscout_panel.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/meals/presentation/screens/meal_page_body.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_details/meal_charts_section.dart';
import 'package:diabeatthis/features/meals/data/models/meal_analysis_data.dart';
import 'package:diabeatthis/features/meals/presentation/models/meal_page_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/common/history/nightscout_statistics_fixture.dart';
import '../../test/common/presentation/caregiver_audit_fixture.dart';
import '../../test/common/presentation/family_collection_fixtures.dart';

class PreviewNotifications extends InAppNotificationCenter {
  @override
  InAppNotificationState build() => const InAppNotificationState();
}

final demoNow = DateTime(2026, 10, 14, 10, 15);

// The real family planning UI, with only its backend listener replaced.
class PreviewPlanningPage extends FamilyPlanningPage {
  const PreviewPlanningPage({required super.view, super.headerBuilder})
    : super(embedded: true);

  @override
  FamilyPlanningPageState createState() => PreviewPlanningState();
}

class PreviewPlanningState extends FamilyPlanningPageState {
  @override
  bool get cloudConnected => true;
  @override
  void start() {}
}

class PreviewNightscout extends StatisticsNightscout {
  @override
  Future<Duration?> getLatestSensorChangeAge() async => const Duration(days: 3);
  @override
  Future<Duration?> getLatestInsulinChangeAge() async =>
      const Duration(days: 1);

  @override
  Future<List<Glucose>> fetchGlucoseBetween(
    DateTime start,
    DateTime end,
  ) async {
    return [
      for (
        var t = start;
        !t.isAfter(end) && !t.isAfter(demoNow);
        t = t.add(const Duration(minutes: 5))
      )
        Glucose(
          externalId: 'demo-${t.millisecondsSinceEpoch}',
          source: GlucoseSource.cloud,
          date: t,
          sgv:
              (131 +
                      38 * math.sin(t.difference(demoNow).inMinutes / 52) +
                      21 * math.sin(t.difference(demoNow).inMinutes / 19))
                  .round(),
          direction: 'Flat',
        ),
    ];
  }
}

void seed(CaregiverAuditFixture fixture, bool pl) {
  final rows = fixture.family.rows..clear();
  String l(String polish, String english) => pl ? polish : english;
  void add(String kind, int id, Map<String, dynamic> payload) {
    rows['$kind/$id'] = mirrorRow(kind, id, payload);
  }

  int time(int hour, int minute, [int day = 14]) =>
      DateTime(2026, 10, day, hour, minute).millisecondsSinceEpoch;
  final foods = [
    (l('Jabłko', 'Apple'), 'apple', 12.0, 0.2, 0.3, 2.4),
    (
      l('Chleb pełnoziarnisty', 'Wholegrain bread'),
      'bread',
      41.0,
      4.0,
      9.0,
      7.0,
    ),
    (l('Jogurt naturalny', 'Plain yoghurt'), 'milk', 4.7, 3.1, 3.6, 0.0),
    (l('Banan', 'Banana'), 'banana', 20.0, 0.3, 1.1, 2.6),
    (l('Borówki', 'Blueberries'), 'blueberries', 12.0, .3, .7, 2.4),
    (l('Ser żółty', 'Cheese'), 'cheese', 1.0, 27.0, 25.0, 0.0),
  ];
  for (var i = 0; i < foods.length; i++) {
    final f = foods[i];
    add('ingredients', i + 1, {
      'name': f.$1,
      'brand': '',
      'carbs_per_100g': f.$3,
      'fat_per_100g': f.$4,
      'protein_per_100g': f.$5,
      'fiber_per_100g': f.$6,
      'carbs_label_mode': 'eu',
      'nutrition_confidence': 1.0,
      'is_reference': 0,
      'icon_asset_path': 'assets/icons/food/${f.$2}.png',
      'created_at': time(7, 0, 10),
      'updated_at': time(7, 0, 10),
    });
  }
  final meals = [
    (
      10,
      l('Owsianka z borówkami', 'Porridge with blueberries'),
      'breakfast',
      'eaten',
      time(7, 15),
    ),
    (
      11,
      l('Kanapki do szkoły', 'School lunchbox'),
      'secondBreakfast',
      'planned',
      time(10, 30),
    ),
    (
      12,
      l('Makaron z warzywami', 'Pasta with vegetables'),
      'lunch',
      'planned',
      time(14, 0),
    ),
    (
      13,
      l('Jogurt i owoce', 'Yoghurt and fruit'),
      'afternoonSnack',
      'planned',
      time(16, 30),
    ),
    (
      14,
      l(
        'Kotlet z ziemniakami · restauracja',
        'Cutlet and potatoes · restaurant',
      ),
      'dinner',
      'summarized',
      time(18, 0, 13),
    ),
    (
      15,
      l('Kanapki do szkoły', 'School lunchbox'),
      'secondBreakfast',
      'summarized',
      time(10, 30, 13),
    ),
  ];
  for (final meal in meals) {
    add('meals', meal.$1, {
      'name': meal.$2,
      'status': meal.$4,
      'purpose': 'meal',
      'category': meal.$3,
      'planned_at': meal.$5,
      'created_at': time(7, 0, 10),
      'updated_at': meal.$5,
      if (meal.$4 == 'summarized') 'summarized_at': meal.$5 + 7200000,
      if (meal.$4 != 'planned') 'eaten_at': meal.$5 + 900000,
    });
  }
  for (final (i, ingredient, amount) in [
    (21, 2, 67.6),
    (22, 6, 28.4),
    (23, 1, 100.0),
  ]) {
    add('mealIngredients', i, {
      'meal_id': 11,
      'ingredient_id': ingredient,
      'amount': amount,
      'quantity_confidence': 1.0,
      'grams_per_portion_used': 1.0,
      'entry_type': 'base',
      'created_at': time(7, 0, 10),
      'updated_at': time(7, 0, 10),
    });
  }
  for (final (id, name, duration) in [
    (31, l('WF', 'PE class'), 45),
    (32, l('Trening piłki', 'Football practice'), 60),
    (33, l('Spacer', 'Walk'), 30),
  ]) {
    add('activities', id, {
      'name': name,
      'duration_minutes': duration,
      'percentage_pre': 100,
      'percentage_post': 100,
    });
    add('activityLogs', id + 10, {
      'activity_id': id,
      'started_at': time(16, 0, 13 - (id - 31)),
      'ended_at': time(16, 0, 13 - (id - 31)) + duration * 60000,
      'summarized_at': time(18, 0, 13 - (id - 31)),
      'intensity': 'moderate',
      'created_at': time(7, 0, 10),
      'updated_at': time(18, 0, 13 - (id - 31)),
    });
  }
}

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final lang in ['pl', 'en']) {
    testWidgets('capture $lang synthetic app screens', (tester) async {
      LanguageStrings.setSelectedLocale(Locale(lang));
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final materialFonts =
            '${Platform.environment['FLUTTER_ROOT'] ?? '/home/herdr/flutter'}/bin/cache/artifacts/material_fonts';
        final font = FontLoader('Roboto');
        for (final weight in ['Regular', 'Medium', 'Bold']) {
          font.addFont(
            File(
              '$materialFonts/Roboto-$weight.ttf',
            ).readAsBytes().then(ByteData.sublistView),
          );
        }
        await font.load();
        for (final family in ['Ahem', 'sans-serif', 'monospace']) {
          await (FontLoader(family)..addFont(
                File(
                  '$materialFonts/Roboto-Regular.ttf',
                ).readAsBytes().then(ByteData.sublistView),
              ))
              .load();
        }
        await (FontLoader('MaterialIcons')..addFont(
              File(
                '$materialFonts/MaterialIcons-Regular.otf',
              ).readAsBytes().then(ByteData.sublistView),
            ))
            .load();
        await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/lucide.ttf',
              ),
            ))
            .load();
      });
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      final chat = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(chat.close);
      seed(fixture, lang == 'pl');
      final ns = PreviewNightscout();
      final readings = await ns.fetchGlucoseBetween(
        demoNow.subtract(const Duration(hours: 3)),
        demoNow,
      );
      final key = GlobalKey();
      final mealState = FamilyMealDetails(
        fixture.family.rows.values.toList(),
      ).build(11, 'portion', includePlannedPreview: true)!;
      final previousMeal = FamilyMealDetails(
        fixture.family.rows.values.toList(),
      ).build(14, 'portion')!;
      final start = previousMeal.details.meal.analysisTime;
      final chartStart = start.subtract(const Duration(minutes: 45));
      final chartEnd = start.add(const Duration(hours: 6));
      final summaryState = MealPageState(
        details: previousMeal.details,
        analysis: MealAnalysisData(
          chartStart: chartStart,
          chartEnd: chartEnd,
          expectedChartEnd: chartEnd,
          eventStart: chartStart,
          eventEnd: chartEnd,
          mealTime: start,
          glucoseReadings: [
            for (var m = -45; m <= 360; m += 5)
              Glucose(
                externalId: 'preview-$m',
                source: GlucoseSource.cloud,
                date: start.add(Duration(minutes: m)),
                sgv:
                    (112 +
                            83 * math.exp(-math.pow((m - 82) / 65, 2)) +
                            7 * math.sin(m / 30))
                        .round(),
                direction: 'Flat',
              ),
          ],
          treatments: const [],
          temporaryTargets: const [],
          deviceStatuses: const [],
          linkedActivities: const [],
          linkedMeals: const [],
          timelineEvents: const [],
        ),
      );
      final captures = <(String, int, int, Widget, Brightness)>[
        (
          'summary',
          0,
          0,
          Scaffold(
            appBar: AppBar(
              title: Text(lang == 'pl' ? 'Szczegóły posiłku' : 'Meal details'),
              leading: const BackButton(),
            ),
            body: MealPageBody.controlled(
              controller: MealPreviewController(
                summaryState,
                showAnalysis: true,
              ),
            ),
          ),
          Brightness.light,
        ),
        (
          'home',
          0,
          0,
          PreviewPlanningPage(
            view: FamilyPlanningView.home,
            headerBuilder: (busy, failed, ready) =>
                const CaregiverNightscoutPanel(syncReady: true),
          ),
          Brightness.light,
        ),
        (
          'meal',
          0,
          0,
          Scaffold(
            appBar: AppBar(
              title: Text(lang == 'pl' ? 'Szczegóły posiłku' : 'Meal details'),
              leading: const BackButton(),
            ),
            body: MealPageBody.controlled(
              controller: MealPreviewController(mealState),
            ),
          ),
          Brightness.light,
        ),
        (
          'catalog',
          3,
          0,
          const PreviewPlanningPage(view: FamilyPlanningView.ingredients),
          Brightness.light,
        ),
        (
          'history',
          2,
          0,
          const PreviewPlanningPage(view: FamilyPlanningView.meals),
          Brightness.light,
        ),
        (
          'activity',
          2,
          1,
          const PreviewPlanningPage(view: FamilyPlanningView.activities),
          Brightness.light,
        ),
        (
          'day',
          1,
          0,
          CaregiverDayView(
            date: DateUtils.dateOnly(demoNow),
            today: DateUtils.dateOnly(demoNow),
            onDateSelected: (_) {},
            onRefresh: () async {},
          ),
          Brightness.dark,
        ),
        (
          'family',
          0,
          0,
          PreviewPlanningPage(
            view: FamilyPlanningView.home,
            headerBuilder: (busy, failed, ready) =>
                const CaregiverNightscoutPanel(syncReady: true),
          ),
          Brightness.dark,
        ),
      ];
      for (final (name, destination, category, content, brightness)
          in captures) {
        await withClock(Clock.fixed(demoNow), () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                networkConnectionProvider.overrideWith((_) => Stream.value([])),
                familyChatLocalStoreProvider.overrideWithValue(chat),
                inAppNotificationCenterProvider.overrideWith(
                  PreviewNotifications.new,
                ),
                googleAccountProvider.overrideWith(
                  (_) => Stream.value(
                    GoogleAccount(
                      uid: 'parent',
                      displayName: lang == 'pl' ? 'Opiekun' : 'Caregiver',
                    ),
                  ),
                ),
                applicationDeviceModeProvider.overrideWith(
                  (_) async => ApplicationDeviceMode.caregiver,
                ),
                authenticatedFamilyTransportProvider.overrideWithValue(
                  fixture.transport,
                ),
                familyPlanningSessionProvider.overrideWith(
                  (_, _) => fixture.family,
                ),
                familyMealHistorySessionProvider.overrideWith(
                  (_, _) => fixture.family,
                ),
                familyActivityHistorySessionProvider.overrideWith(
                  (_, _) => fixture.family,
                ),
                nightscoutRepositoryProvider.overrideWith((_) async => ns),
                databaseProvider.overrideWith(
                  (_) => throw StateError('No real patient database'),
                ),
                dashboardMealsProvider.overrideWith(
                  (_) => Stream.value(
                    familyPlanningMeals(
                      fixture.family.rows.values,
                      dashboardDay: demoNow,
                      newestFirst: false,
                    ),
                  ),
                ),
                caregiverVisibleStateProvider.overrideWithValue(
                  CaregiverRefreshState(
                    snapshot: CaregiverNightscoutSnapshot(
                      glucose: readings,
                      targetFetched: true,
                      hasFailures: false,
                    ),
                  ),
                ),
                timeNowProvider.overrideWith((_) => Stream.value(demoNow)),
              ],
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: Locale(lang),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: applicationThemeData(
                  brightness: brightness,
                  textTheme: ThemeData(
                    brightness: brightness,
                  ).textTheme.apply(fontFamily: 'Roboto'),
                ),
                home: RepaintBoundary(
                  key: key,
                  child: ApplicationBackdrop(
                    child: name == 'meal' || name == 'summary'
                        ? content
                        : DashboardShell(
                            destination: destination,
                            category: category,
                            onDestination: (_) {},
                            onCategory: (_) {},
                            actions: const DashboardFAB(),
                            body: content,
                          ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            for (final entry in fixture.family.rows.values.where(
              (row) => row['kind'] == 'ingredients',
            )) {
              final path =
                  (entry['payload'] as Map)['icon_asset_path'] as String;
              await precacheImage(
                ResizeImage.resizeIfNeeded(40, null, AssetImage(path)),
                key.currentContext!,
              );
            }
          });
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          Future<void> saveScreen(String fileName) async {
            await tester.runAsync(() async {
              final boundary =
                  key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 2);
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              final dir = Directory('hosting/public/screens/$lang')
                ..createSync(recursive: true);
              await File(
                '${dir.path}/$fileName.png',
              ).writeAsBytes(bytes.buffer.asUint8List());
              image.dispose();
            });
          }

          await saveScreen(name);
          if (name == 'summary') {
            // Scroll the real detail tab to the actual chart.
            await tester.ensureVisible(find.byType(MealChartsSection));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await saveScreen('summary-chart');
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        });
      }
    }, skip: !enabled);
  }
}
