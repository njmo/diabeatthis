// Offline screenshots of the normal meal completion and add-on widgets.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_active_meal_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_meal_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/models/family_meal_details.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal/meal_add_on_bolus_context.dart';
import 'package:diabeatthis/common/meal/meal_add_on_progress.dart';
import 'package:diabeatthis/common/meal/meal_completion_timing.dart';
import 'package:diabeatthis/common/meal/meal_treatment_surplus.dart';
import 'package:diabeatthis/common/monitoring/meal_wait_status.dart';
import 'package:diabeatthis/common/platform/network_connection_provider.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_home_view.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_shell.dart';
import 'package:diabeatthis/common/presentation/dashboard/glucose_freshness_provider.dart';
import 'package:diabeatthis/common/presentation/details/meal_preview_controller.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/common/widgets/meal_progress/meal_progress_section_heading.dart';
import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' show DatabaseImpl;
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/definitions/event/eat_now_notification_definition.dart';
import 'package:diabeatthis/core/notifications/domain/events/eat_now_event_notification.dart';
import 'package:diabeatthis/core/notifications/in_app/in_app_notification_center.dart';
import 'package:diabeatthis/core/notifications/in_app/widgets/in_app_notification_host.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_nightscout_snapshot.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_refresh_state.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_visible_state_provider.dart';
import 'package:diabeatthis/features/caregiver/presentation/widgets/caregiver_nightscout_panel.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/nightscout_dashboard.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_local_store_provider.dart';
import 'package:diabeatthis/features/meal_summary/presentation/controllers/meal_summary_controller.dart';
import 'package:diabeatthis/features/meal_summary/presentation/models/meal_summary_draft.dart';
import 'package:diabeatthis/features/meal_summary/presentation/models/meal_summary_item_draft.dart';
import 'package:diabeatthis/features/meal_summary/presentation/providers/meal_completion_context_provider.dart';
import 'package:diabeatthis/features/meal_summary/presentation/screens/meal_add_on_editor.dart';
import 'package:diabeatthis/features/meal_summary/presentation/screens/meal_completion_view.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_activation_guard_provider.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_add_on_bolus_context_provider.dart';
import 'package:diabeatthis/features/meals/presentation/models/meal_page_state.dart';
import 'package:diabeatthis/features/meals/presentation/screens/meal_page_body.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_list_today.dart';
import 'package:diabeatthis/foreground/providers/blood_sugar_value_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'capture_feature_screens_test.dart' show loadFonts;
import 'capture_screens_test.dart' show PreviewNotifications;

class PreviewPortionController extends MealSummaryControllerNotifier {
  PreviewPortionController(this.draft);

  final MealSummaryDraft draft;

  @override
  Future<MealSummaryDraft> build(int mealId) async => draft;
}

class PreviewPortionGlucose extends BloodSugarValueNotifier {
  @override
  Glucose build() => Glucose(
    externalId: 'landing-glucose',
    source: GlucoseSource.cloud,
    date: clock.now(),
    sgv: 129,
    direction: 'Flat',
  );
}

class PreviewMealReadyNotifications extends PreviewNotifications {
  PreviewMealReadyNotifications(this.notice);

  final EatNowNotificationEvent notice;

  @override
  InAppNotificationState build() => InAppNotificationState(
    banners: [
      InAppBanner(
        id: 1,
        event: notice,
        definition: mealReadyNotificationDefinition,
      ),
    ],
  );
}

MealPageState sharedPortion(DateTime plannedAt, String meal, String sandwich) {
  final at = plannedAt.millisecondsSinceEpoch;
  final endedAt = plannedAt
      .add(const Duration(minutes: 15))
      .millisecondsSinceEpoch;
  Map<String, dynamic> row(String kind, int id, Map<String, dynamic> values) =>
      {
        'kind': kind,
        'payload': {'id': id, 'created_at': at, 'updated_at': at, ...values},
      };
  Map<String, dynamic> snapshot(int id, String type, double portions) =>
      row('mealSnapshots', id, {
        'meal_id': 1,
        'snapshot_type': type,
        'total_grams': 82 * portions,
        'total_carbs_g': 20 * portions,
        'total_net_carbs_g': 20 * portions,
        'total_fiber_g': 2 * portions,
        'total_fat_g': 4 * portions,
        'total_protein_g': 6 * portions,
        'total_calories_kcal': 140 * portions,
        'ingredients_count': 1,
      });
  return FamilyMealDetails([
    row('meals', 1, {
      'name': meal,
      'status': 'summarized',
      'purpose': 'meal',
      'planned_at': at,
      'summarized_at': endedAt,
      'updated_at': endedAt,
    }),
    row('ingredients', 1, {
      'name': sandwich,
      'brand': '',
      'carbs_per_100g': 20 / .82,
      'fiber_per_100g': 2 / .82,
      'fat_per_100g': 4 / .82,
      'protein_per_100g': 6 / .82,
      'carbs_label_mode': 'eu',
      'nutrition_confidence': 1.0,
      'is_reference': 0,
    }),
    row('mealIngredients', 1, {
      'meal_id': 1,
      'ingredient_id': 1,
      'amount': 2.0,
      'consumed_amount': 1.5,
      'consumed_confidence': 0.25,
      'quantity_confidence': 1.0,
      'grams_per_portion_used': 82.0,
      'entry_type': 'base',
    }),
    snapshot(1, 'planned', 2),
    snapshot(2, 'consumed', 1.5),
  ]).build(1, '1 × 82 g')!;
}

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final lang in ['pl', 'en']) {
    testWidgets('capture meal portion and add-on $lang', (tester) async {
      final polish = lang == 'pl';
      final locale = Locale(lang);
      final strings = lookupAppLocalizations(locale);
      LanguageStrings.setSelectedLocale(locale);
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final database = DatabaseImpl(NativeDatabase.memory());
      addTearDown(database.close);
      final chat = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(chat.close);

      final plannedAt = DateTime(2026, 10, 14, 10, 30);
      final now = plannedAt.add(const Duration(hours: 10));
      final mealName = polish ? 'Kanapki do szkoły' : 'School lunchbox';
      final sandwichName = polish ? 'Kanapka' : 'Sandwich';
      final meal = Meal(
        id: 1,
        name: mealName,
        status: 'eating',
        plannedAt: plannedAt,
      );
      final addOnMeal = Meal(
        id: 1,
        name: mealName,
        status: 'eating-extra',
        plannedAt: plannedAt,
      );
      final waitingMeal = Meal(
        id: meal.id,
        name: mealName,
        status: 'bolused-waiting',
        plannedAt: plannedAt,
      );
      final schoolPlan = Meal(
        id: meal.id,
        name: mealName,
        status: 'planned',
        plannedAt: plannedAt,
      );
      final addOn = MealAddOnBolusContext(
        originalStatus: 'bolused-eating',
        eatingStartedAt: plannedAt,
        requestedAt: plannedAt.add(const Duration(minutes: 8)),
        coveredCarbs: 40,
        statusCoveredCarbs: 40,
        reportedExtendedCarbs: 0,
        requestedCarbs: 20,
        requestedExtendedCarbs: 0,
        awaitingBolus: true,
        bolusConfirmed: false,
        additionalServing: true,
        bolusBeforeExtra: true,
      );
      final plannedMeals = [
        Meal(
          id: 2,
          name: polish ? 'Makaron z warzywami' : 'Pasta with vegetables',
          status: 'planned',
          plannedAt: DateTime(2026, 10, 14, 14),
        ),
        Meal(
          id: 3,
          name: polish ? 'Jogurt i owoce' : 'Yoghurt and fruit',
          status: 'planned',
          plannedAt: DateTime(2026, 10, 14, 16, 30),
        ),
      ];
      final readings = [
        for (var minutes = 0; minutes < 180; minutes += 5)
          Glucose(
            externalId: 'landing-glucose-$minutes',
            source: GlucoseSource.cloud,
            date: addOn.requestedAt.subtract(Duration(minutes: minutes)),
            sgv:
                (126 + 9 * math.cos(minutes / 14) + 18 * math.sin(minutes / 30))
                    .round(),
            direction: 'Flat',
          ),
      ];
      final draft = MealSummaryDraft(
        mealId: meal.id,
        mealStatus: meal.status,
        itemIds: const [1],
        itemsById: {
          1: MealSummaryItemDraft(
            name: sandwichName,
            mealIngredientId: 1,
            plannedAmount: 2,
            reportedAmount: 2,
            amountLabel: polish ? 'szt.' : 'pcs',
            netCarbsPerAmount: 20,
            gramsPerAmount: 82,
            consumedAmount: 1.5,
            consumedConfidence: .25,
          ),
        },
        extraItems: const [],
      );

      final frame = GlobalKey();
      Future<void> capture(
        String name,
        Widget screen,
        String expected, {
        bool review = false,
        bool caregiver = false,
        bool showPlan = false,
        bool openPlan = false,
        EatNowNotificationEvent? notice,
      }) async {
        final activeMeal = showPlan
            ? null
            : notice == null
            ? addOnMeal
            : waitingMeal;
        final captureAt = review
            ? now
            : showPlan
            ? plannedAt.subtract(const Duration(minutes: 20))
            : notice == null
            ? addOn.requestedAt
            : plannedAt;
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              databaseProvider.overrideWithValue(database),
              familyChatLocalStoreProvider.overrideWithValue(chat),
              networkConnectionProvider.overrideWith((_) => Stream.value([])),
              applicationDeviceModeProvider.overrideWith(
                (_) async => caregiver
                    ? ApplicationDeviceMode.caregiver
                    : ApplicationDeviceMode.patient,
              ),
              googleAccountProvider.overrideWith(
                (_) => Stream.value(
                  GoogleAccount(
                    uid: caregiver ? 'landing-caregiver' : 'landing-child',
                    displayName: caregiver
                        ? (polish ? 'Opiekun' : 'Caregiver')
                        : (polish ? 'Dziecko' : 'Child'),
                  ),
                ),
              ),
              inAppNotificationCenterProvider.overrideWith(
                notice == null
                    ? PreviewNotifications.new
                    : () => PreviewMealReadyNotifications(notice),
              ),
              caregiverVisibleStateProvider.overrideWithValue(
                CaregiverRefreshState(
                  lastSuccess: addOn.requestedAt,
                  snapshot: CaregiverNightscoutSnapshot(
                    glucose: readings,
                    targetFetched: true,
                    hasFailures: false,
                  ),
                ),
              ),
              mealSummaryControllerProvider.overrideWith2(
                (_) => PreviewPortionController(draft),
              ),
              mealCompletionContextProvider(1).overrideWith(
                (_) async => MealCompletionContext(
                  meal: meal,
                  hasRecordedBolus: review,
                  timing: MealCompletionTiming(
                    startedAt: now.subtract(const Duration(hours: 10)),
                    endedAt: now.subtract(
                      const Duration(hours: 9, minutes: 45),
                    ),
                    endStatus: 'eaten',
                  ),
                ),
              ),
              timeNowProvider.overrideWithValue(AsyncData(captureAt)),
              dashboardWallClockProvider.overrideWithValue(() => captureAt),
              if (notice != null)
                mealWaitStatusProvider.overrideWith(
                  (_) async => (
                    mealId: waitingMeal.id,
                    startedAt: plannedAt.subtract(
                      Duration(minutes: notice.minutes),
                    ),
                    deadline: plannedAt,
                    waitingForExtendedCarbs: false,
                  ),
                ),
              bloodSugarValueProvider.overrideWith(PreviewPortionGlucose.new),
              dashboardMealsProvider.overrideWith(
                (_) => Stream.value([
                  activeMeal ?? schoolPlan,
                  if (notice == null) ...plannedMeals,
                ]),
              ),
              anyMealBlockingActivationProvider.overrideWith(
                (_) => Stream.value(activeMeal),
              ),
              mealTreatmentSurplusesProvider.overrideWith(
                (_) => Stream.value({}),
              ),
              mealAddOnBolusContextProvider(1).overrideWith(
                (_) => Stream.value(notice == null ? addOn : null),
              ),
            ],
            child: MaterialApp(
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
                child: ApplicationBackdrop(
                  child: notice == null
                      ? child!
                      : InAppNotificationHost(child: child!),
                ),
              ),
              home: screen,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (openPlan) {
          await tester.tap(find.text(mealName));
          await tester.pumpAndSettle();
        }
        if (review) {
          await tester.tap(find.text(strings.mealCompletionSave));
          await tester.pumpAndSettle();
        }
        expect(find.text(expected), findsWidgets);
        if (notice != null) {
          expect(find.text(notice.body), findsOneWidget);
          expect(find.text(strings.mealProgressWaitElapsed), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (frame.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 2);
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File(
            'hosting/public/screens/$lang/$name.png',
          ).writeAsBytes(png.buffer.asUint8List());
          image.dispose();
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      Widget dashboard({
        required bool caregiver,
        List<Glucose>? childReadings,
      }) => DashboardShell(
        destination: 0,
        category: 0,
        onDestination: (_) {},
        onCategory: (_) {},
        actions: const DashboardFAB(),
        body: DashboardHomeView(
          children: [
            if (caregiver)
              const CaregiverNightscoutPanel(syncReady: true)
            else
              DashboardNightscoutPanel(
                glucose: (childReadings ?? readings).first,
                deviceStatus: null,
                history: childReadings ?? readings,
                lastUpdate: null,
                syncRibbon: const SizedBox.shrink(),
                showLocalLowTreatmentSuggestion: false,
                useDeviceGlucose: true,
              ),
            const SizedBox(height: 8),
            if (caregiver)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MealProgressSectionHeading(
                      title: strings.mealProgressCurrent,
                    ),
                    FamilyActiveMealCard(
                      name: mealName,
                      status: addOnMeal.status!,
                      now: addOn.requestedAt,
                      plannedAt: plannedAt,
                      addOn: addOnProgressForContext(addOn),
                      monitoring: true,
                      history: const ['bolused-eating', 'eating-extra'],
                    ),
                    MealProgressSectionHeading(
                      title: strings.dashboardPlannedMealsTitle,
                    ),
                    for (final plannedMeal in plannedMeals)
                      FamilyPlannedMealCard(
                        meal: plannedMeal,
                        locked: false,
                        compact: true,
                        onOpen: () {},
                      ),
                  ],
                ),
              )
            else
              const MealListToday(),
          ],
        ),
      );

      await withClock(Clock.fixed(now), () async {
        await capture(
          'meal-portion-confidence',
          const MealCompletionView(mealId: 1, startAdjusted: true),
          strings.mealSummaryConfidenceQuestion,
        );
        await capture(
          'meal-add-on',
          MealAddOnEditor(meal: meal, totalMultiplier: 1.5),
          strings.mealAddOnTotalAmount,
        );
        await capture(
          'meal-shortfall-child',
          const MealCompletionView(mealId: 1, startAdjusted: true),
          strings.mealCompletionCorrectionProposal(-10),
          review: true,
        );
        final familyMeal = sharedPortion(plannedAt, mealName, sandwichName);
        await capture(
          'meal-shortfall-caregiver',
          Scaffold(
            appBar: AppBar(title: Text(strings.mealReviewPageTitle)),
            body: MealPageBody.controlled(
              controller: MealPreviewController(familyMeal),
            ),
          ),
          sandwichName,
        );
        await capture(
          'meal-add-on-request-child',
          dashboard(caregiver: false),
          strings.mealNextStepGrams(20),
        );
        await capture(
          'meal-add-on-request-caregiver',
          dashboard(caregiver: true),
          strings.mealStatusWaitingForBolus,
          caregiver: true,
        );
      });
      final startAt = plannedAt.subtract(const Duration(minutes: 20));
      await withClock(Clock.fixed(startAt), () async {
        final startReadings = readings
            .map(
              (reading) => reading.copyWith(
                date: reading.date.subtract(
                  addOn.requestedAt.difference(startAt),
                ),
              ),
            )
            .toList();
        final childDashboard = dashboard(
          caregiver: false,
          childReadings: startReadings,
        );
        await capture('meal-start', childDashboard, mealName, showPlan: true);
        await capture(
          'meal-start-choice',
          childDashboard,
          strings.mealStatusEatChoice,
          showPlan: true,
          openPlan: true,
        );
      });
      await withClock(Clock.fixed(plannedAt), () async {
        final notice = EatNowNotificationEvent(
          mealId: waitingMeal.id,
          minutes: 15,
        );
        final notificationReadings = readings
            .map(
              (reading) => reading.copyWith(
                date: reading.date.subtract(
                  addOn.requestedAt.difference(plannedAt),
                ),
              ),
            )
            .toList();
        await capture(
          'meal-ready-notification',
          dashboard(caregiver: false, childReadings: notificationReadings),
          notice.title,
          notice: notice,
        );
      });
    }, skip: !enabled);
  }
}
