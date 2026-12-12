// Offline activity planning and reminder screenshots with fictional data.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family/family_status.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_activity_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences_provider.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:diabeatthis/common/platform/network_connection_provider.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_home_view.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_shell.dart';
import 'package:diabeatthis/common/presentation/dashboard/glucose_freshness_provider.dart';
import 'package:diabeatthis/common/presentation/details/activity_log_preview_controller.dart';
import 'package:diabeatthis/common/temporary_targets/temp_target_policy.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/common/widgets/swipeable_cards.dart';
import 'package:diabeatthis/core/data_sources/nightscout/nightscout_storage_keys.dart';
import 'package:diabeatthis/core/domain/model/activity.dart';
import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/core/domain/model/temporary_target.dart';
import 'package:diabeatthis/core/domain/model/treat.dart';
import 'package:diabeatthis/core/drift/database_impl.dart'
    show ActivityCompanion, DatabaseImpl;
import 'package:diabeatthis/core/drift/mappers/meal_drift_mapper.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/definitions/event/temp_target_notification_definition.dart';
import 'package:diabeatthis/core/notifications/domain/events/temp_target_notification.dart';
import 'package:diabeatthis/core/notifications/in_app/in_app_notification_center.dart';
import 'package:diabeatthis/core/notifications/in_app/widgets/in_app_notification_host.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_draft.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_schedule_draft.dart';
import 'package:diabeatthis/features/activity/data/domain/use_cases/auto_finish_activity_use_case.dart';
import 'package:diabeatthis/features/activity/data/models/activity_log_analysis_data.dart';
import 'package:diabeatthis/features/activity/data/models/activity_log_details_data.dart';
import 'package:diabeatthis/features/activity/data/providers/activity_provider.dart';
import 'package:diabeatthis/features/activity/data/services/activity_schedule_service.dart';
import 'package:diabeatthis/features/activity/presentation/models/activity_log_page_state.dart';
import 'package:diabeatthis/features/activity/presentation/widgets/activity_definition_sheet.dart';
import 'package:diabeatthis/features/activity/presentation/widgets/activity_log_body.dart';
import 'package:diabeatthis/features/dashboard/data/meal_dialog_controller.dart';
import 'package:diabeatthis/features/dashboard/data/meal_dialog_state.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/temporary_target_ui_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/data/utils/meal_advisor.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_status_card.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/meal_target_picker_sheet.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/nightscout_dashboard.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_local_store_provider.dart';
import 'package:diabeatthis/features/meal_advisor/domain/models/meal_activity_windows.dart';
import 'package:diabeatthis/features/meal_advisor/domain/use_cases/get_meal_activity_advice_use_case.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_list_today.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'capture_feature_screens_test.dart' show loadFonts;
import 'capture_screens_test.dart' show PreviewNotifications;

class ActivityCaptureDraft extends ActivityDraftNotifier {
  ActivityCaptureDraft(this.draft);

  final ActivityDraft draft;

  @override
  ActivityDraft build() => draft;
}

class ActivityCaptureInbox extends MealDecisionRemoteController {
  @override
  MealDecisionRemoteInbox build() => const MealDecisionRemoteInbox();
}

class ActivityCaptureMealDialog extends MealDialogController {
  ActivityCaptureMealDialog(this.previewState);

  final MealDialogState previewState;

  @override
  MealDialogState build(int mId, MealDialogStep initialStep) => previewState;
}

class ActivityCaptureNotice extends PreviewNotifications {
  ActivityCaptureNotice(this.event);

  final TempTargetNotificationEvent event;

  @override
  InAppNotificationState build() => InAppNotificationState(
    banners: [
      InAppBanner(
        id: 1,
        event: event,
        definition: tempTargetNotificationDefinition,
      ),
    ],
  );
}

class ActivityCaptureTarget extends TemporaryTargetUiNotifier {
  ActivityCaptureTarget(this.target);

  final TemporaryTarget target;

  @override
  TemporaryTarget build() => target;
}

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final language in ['pl', 'en']) {
    testWidgets('capture activity course $language', (tester) async {
      final locale = Locale(language);
      final strings = lookupAppLocalizations(locale);
      LanguageStrings.setSelectedLocale(locale);
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await initializeDateFormatting(language);
      await loadFonts(tester);

      final start = DateTime(2026, 10, 12, 17);
      final end = start.add(const Duration(minutes: 45));
      final chartStart = start.subtract(const Duration(minutes: 30));
      final chartEnd = end.add(const Duration(minutes: 30));
      final activity = ActivityLogDetailsData(
        id: 1,
        activityId: 1,
        activityName: language == 'pl'
            ? 'Trening piłki nożnej'
            : 'Football practice',
        percentagePre: 100,
        percentagePost: 100,
        durationMinutes: 45,
        startedAt: start,
        endedAt: end,
        intensity: 'moderate',
        notes: null,
        summarizedAt: end,
        isSynced: true,
        createdAt: start,
        updatedAt: end,
      );
      // Invented readings at five-minute intervals. Practice spans samples 6–15.
      const readings = [
        127,
        131,
        135,
        140,
        143,
        143,
        141,
        135,
        127,
        116,
        105,
        94,
        83,
        72,
        64,
        67,
        74,
        82,
        91,
        99,
        104,
        106,
      ];
      final analysis = ActivityLogAnalysisData(
        chartStart: chartStart,
        chartEnd: chartEnd,
        activityStart: start,
        activityEnd: end,
        glucoseReadings: [
          for (var index = 0; index < readings.length; index++)
            Glucose(
              externalId: 'activity-course-preview-$index',
              source: GlucoseSource.cloud,
              date: chartStart.add(Duration(minutes: 5 * index)),
              sgv: readings[index],
              direction: '',
            ),
        ],
        deviceStatuses: const [],
        chartTreatments: [
          Treat(
            externalId: 'activity-course-preview-event',
            createdAt: end,
            carbs: 10,
          ),
        ],
        activityTargets: const [],
        preActivityMeals: const [],
        deviceStatusAtStart: null,
      );
      final frame = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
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
          home: Scaffold(
            appBar: AppBar(title: Text(strings.activityLogTitle)),
            body: ActivityLogBody.controlled(
              controller: ActivityLogPreviewController(
                ActivityLogPageState(
                  data: activity,
                  analysis: AsyncData(analysis),
                ),
                showAnalysis: true,
              ),
              onTimestampSelected: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tabs = tester.widget<SwipeableCards>(find.byType(SwipeableCards));
      tabs.controller.animateTo(tabs.labels.indexOf(strings.activityTabCourse));
      await tester.pumpAndSettle();
      expect(
        find.text(strings.activityChartEventsTitle).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File(
          'hosting/public/screens/$language/activity-course.png',
        ).writeAsBytes(bytes.buffer.asUint8List());
        image.dispose();
      });
    }, skip: !enabled);

    testWidgets('capture activity plans and reminders $language', (
      tester,
    ) async {
      final locale = Locale(language);
      final strings = lookupAppLocalizations(locale);
      LanguageStrings.setSelectedLocale(locale);
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        nightscoutUrlKey: 'https://preview.invalid',
      });
      final database = DatabaseImpl(NativeDatabase.memory());
      final chat = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      addTearDown(chat.close);
      await loadFonts(tester);
      final pl = language == 'pl';
      final today = DateTime(2026, 10, 14);
      final previewAt = today.add(const Duration(hours: 16));
      final startsAt = today.add(const Duration(hours: 17));
      final practice = Activity(
        id: 1,
        name: pl ? 'Trening piłki nożnej' : 'Football practice',
        durationMinutes: 45,
        percentagePre: 82,
        percentagePost: 76,
      );
      final schedule = ActivityScheduleDraft(
        weekdays: {DateTime.monday, DateTime.wednesday},
        validFrom: today,
        confirmationMode: 'previous_day',
      );
      final before = Meal(
        id: 1,
        name: pl ? 'Kanapka przed treningiem' : 'Pre-practice sandwich',
        plannedAt: today.add(const Duration(hours: 16, minutes: 25)),
        status: 'planned',
      );
      final after = Meal(
        id: 2,
        name: pl ? 'Kolacja po treningu' : 'Dinner after practice',
        plannedAt: today.add(const Duration(hours: 18, minutes: 15)),
        status: 'planned',
      );
      final frame = GlobalKey();
      List<Glucose> readingsAt(DateTime at) => [
        for (var i = 0; i < 36; i++)
          Glucose(
            externalId: 'practice-preview-$i',
            source: GlucoseSource.cloud,
            date: at.subtract(Duration(minutes: 5 * i)),
            sgv: 128 + (i.isEven ? i : i - 2) ~/ 3,
            direction: 'Flat',
          ),
      ];

      Future<void> mount(
        Widget home, {
        TempTargetNotificationEvent? notice,
        TemporaryTarget? target,
        DateTime? at,
        MealDialogState? proposal,
        Meal? meal,
      }) async {
        final captureAt = at ?? clock.now();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              databaseProvider.overrideWithValue(database),
              familyChatLocalStoreProvider.overrideWithValue(chat),
              networkConnectionProvider.overrideWith((_) => Stream.value([])),
              applicationDeviceModeProvider.overrideWith(
                (_) async => ApplicationDeviceMode.patient,
              ),
              googleAccountProvider.overrideWith(
                (_) => Stream.value(
                  GoogleAccount(
                    uid: 'activity-preview-child',
                    displayName: pl ? 'Dziecko' : 'Child',
                  ),
                ),
              ),
              secureFamilyStatusProvider.overrideWith(
                (_, _) => Stream.value(const FamilyStatus()),
              ),
              timeNowProvider.overrideWithValue(AsyncData(captureAt)),
              dashboardWallClockProvider.overrideWithValue(() => captureAt),
              dashboardMealsProvider.overrideWith(
                (_) => Stream.value([before, after]),
              ),
              if (target != null)
                temporaryTargetUiProvider.overrideWith(
                  () => ActivityCaptureTarget(target),
                ),
              activityDraftProvider.overrideWith(
                () => ActivityCaptureDraft(
                  ActivityDraft.draft(
                    name: practice.name,
                    durationMinutes: practice.durationMinutes,
                    percentagePre: practice.percentagePre,
                    percentagePost: practice.percentagePost,
                  ),
                ),
              ),
              mealDecisionPreferencesProvider.overrideWithValue(
                const MealDecisionPreferences(),
              ),
              mealDecisionRemoteControllerProvider.overrideWith(
                ActivityCaptureInbox.new,
              ),
              if (proposal != null)
                mealDialogControllerProvider(
                  meal!.id,
                  MealDialogStep.choose,
                ).overrideWith(() => ActivityCaptureMealDialog(proposal)),
              inAppNotificationCenterProvider.overrideWith(
                notice == null
                    ? PreviewNotifications.new
                    : () => ActivityCaptureNotice(notice),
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
              home: home,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> save(String file, String expected) async {
        final found = find.text(expected).hitTestable();
        expect(found, findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (frame.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 2);
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File(
            'hosting/public/screens/$language/$file.png',
          ).writeAsBytes(png.buffer.asUint8List());
          image.dispose();
        });
      }

      Widget page(String title, List<Widget> children) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          children: children,
        ),
      );

      Widget childPlan(DateTime at) {
        final readings = readingsAt(at);
        return DashboardShell(
          destination: 0,
          category: 0,
          onDestination: (_) {},
          onCategory: (_) {},
          actions: const DashboardFAB(),
          body: DashboardHomeView(
            children: [
              DashboardNightscoutPanel(
                glucose: readings.first,
                deviceStatus: null,
                history: readings,
                lastUpdate: null,
                syncRibbon: const SizedBox.shrink(),
                showLocalLowTreatmentSuggestion: false,
                useDeviceGlucose: true,
              ),
              const DashboardStatusCard(),
              const SizedBox(height: 8),
              const MealListToday(),
            ],
          ),
        );
      }

      await withClock(Clock.fixed(previewAt), () async {
        await mount(
          Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ActivityDefinitionSheet(
                draftOnly: true,
                initialSchedule: schedule,
                onScheduleAccepted: (_) {},
              ),
            ),
          ),
        );
        await save(
          'activity-definition',
          strings.activityInsulinSensitivityTitle,
        );
        await tester.scrollUntilVisible(
          find.text(strings.activityScheduleNoEnd),
          280,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await save('activity-recurrence', strings.activitySchedulePrevious);

        await mount(
          page(strings.familyPlanTitle, [
            Text(strings.activityScheduleTitle),
            FamilyPlannedActivityCard(
              startedAt: startsAt.millisecondsSinceEpoch,
              status: 'pending',
              recurring: true,
              durationMinutes: practice.durationMinutes,
              name: practice.name,
              locked: false,
              onConfirm: () {},
              onMove: () {},
              onSkip: () {},
            ),
            FamilyPlannedActivityCard(
              startedAt: startsAt
                  .add(const Duration(days: 5))
                  .millisecondsSinceEpoch,
              status: 'planned',
              recurring: true,
              durationMinutes: practice.durationMinutes,
              name: practice.name,
              locked: false,
              onMove: () {},
              onSkip: () {},
            ),
          ]),
        );
        await save('activity-caregiver-plan', strings.activityScheduleYes);

        await database.activityDao.insertActivity(
          ActivityCompanion.insert(
            name: practice.name,
            durationMinutes: Value(practice.durationMinutes),
            percentagePre: practice.percentagePre,
            percentagePost: practice.percentagePost,
          ),
        );
        await database.into(database.meal).insert(before.toCompanion());
        await database.into(database.meal).insert(after.toCompanion());
        final activityTarget = TemporaryTarget(
          nightscoutId: 'preview-activity-target',
          createdAt: previewAt,
          duration: 105,
          durationInMiliseconds: const Duration(minutes: 105).inMilliseconds,
          targetBottom: TempTargetPolicy.activityTarget,
          targetTop: TempTargetPolicy.activityTarget,
        );
        await mount(childPlan(previewAt), target: activityTarget);
        await tester.tap(find.byTooltip(strings.dashboardAttachActivity));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, practice.name));
        await tester.pumpAndSettle();
        await save('activity-target-attach', strings.dashboardAttachActivity);
        await tester.tap(find.text(strings.settingsCancel));
        await tester.pumpAndSettle();

        final planned = await ActivityScheduleService(database).planOnce(
          activityId: practice.id,
          start: startsAt,
          durationMinutes: practice.durationMinutes,
        );
        for (final (asset, event) in [
          (
            'activity-target-reminder',
            TempTargetNotificationEvent.activity(entityId: 1),
          ),
          (
            'meal-target-reminder',
            TempTargetNotificationEvent.meal(entityId: 1),
          ),
        ]) {
          await mount(childPlan(previewAt), notice: event);
          expect(
            find.text(strings.dashboardPlannedActivityTitle),
            findsOneWidget,
          );
          await save(asset, event.body);
        }

        final mealTarget = TemporaryTarget(
          nightscoutId: 'preview-meal-target',
          createdAt: previewAt.subtract(const Duration(minutes: 5)),
          duration: TempTargetPolicy.mealDuration,
          durationInMiliseconds: const Duration(
            minutes: TempTargetPolicy.mealDuration,
          ).inMilliseconds,
          targetBottom: TempTargetPolicy.mealTarget,
          targetTop: TempTargetPolicy.mealTarget,
        );
        await mount(childPlan(previewAt), target: mealTarget);
        await tester.tap(find.byTooltip(strings.dashboardAttachMeal));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(MealTargetPickerSheet),
            matching: find.widgetWithText(ListTile, before.name),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byTooltip(strings.dashboardChangeLinkedMeal),
          findsOneWidget,
        );
        await save(
          'dashboard-meal-target',
          strings.dashboardMealTempTargetTitle,
        );

        await mount(childPlan(previewAt), target: activityTarget);
        await save(
          'dashboard-activity-target',
          strings.dashboardActivityPreparationTarget(
            TempTargetPolicy.activityTarget,
          ),
        );

        for (final (asset, meal, endedAt, percent) in [
          ('activity-meal-before', before, null, practice.percentagePre),
          (
            'activity-meal-after',
            after,
            startsAt.add(const Duration(minutes: 45)),
            practice.percentagePost,
          ),
        ]) {
          final dose = await GetMealActivityAdviceUseCase(
            loadWindows: () async => const MealActivityWindows(),
            loadActivities: (_, _) async => [
              (
                activity: practice,
                startedAt: startsAt,
                endedAt: endedAt,
                isUnconfirmed: false,
              ),
            ],
            onError: (error, stack) => Error.throwWithStackTrace(error, stack),
          )(mealAt: meal.plannedAt);
          expect(dose?.dosePercent, percent);
          final state = MealDialogState(
            step: MealDialogStep.confirm,
            skipMeal: false,
            advice: MealAdvice(
              MealDecision.bolusAndEatNow,
              null,
              activityDoseSuggestion: dose,
            ),
            carbsGrams: meal.id == before.id ? 32 : 46,
            extendedCarbsGrams: 0,
            activationBlockedByMealName: null,
          );
          await mount(childPlan(previewAt), proposal: state, meal: meal);
          await tester.tap(find.text(meal.name));
          await tester.pumpAndSettle();
          await save(asset, strings.mealActivityDoseProposal(percent));
        }

        final endsAt = startsAt.add(
          Duration(minutes: practice.durationMinutes!),
        );
        expect(
          await AutoFinishActivityUseCase(
            now: () => endsAt,
            finishIfOpen: database.activityDao.finishActivityLogIfOpen,
          )(
            activityLogId: planned.activityLogId!,
            startsAt: startsAt,
            durationMinutes: practice.durationMinutes,
          ),
          isTrue,
        );
        await mount(childPlan(endsAt), at: endsAt);
        await save(
          'dashboard-activity-completed',
          strings.activitySummaryReady,
        );
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, skip: !enabled);
  }
}
