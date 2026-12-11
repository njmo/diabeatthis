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
import 'package:diabeatthis/common/presentation/widgets/activity_occurrence_view.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/domain/model/activity.dart';
import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/core/domain/model/meal.dart';
import 'package:diabeatthis/core/drift/database_impl.dart' show DatabaseImpl;
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/definitions/event/temp_target_notification_definition.dart';
import 'package:diabeatthis/core/notifications/domain/events/temp_target_notification.dart';
import 'package:diabeatthis/core/notifications/in_app/in_app_notification_center.dart';
import 'package:diabeatthis/core/notifications/in_app/widgets/in_app_notification_host.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_draft.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_schedule_draft.dart';
import 'package:diabeatthis/features/activity/data/providers/activity_provider.dart';
import 'package:diabeatthis/features/activity/presentation/widgets/activity_definition_sheet.dart';
import 'package:diabeatthis/features/dashboard/data/meal_dialog_controller.dart';
import 'package:diabeatthis/features/dashboard/data/meal_dialog_state.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/data/utils/meal_advisor.dart';
import 'package:diabeatthis/features/dashboard/presentation/utils/show_meal_status_dialog.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/nightscout_dashboard.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_local_store_provider.dart';
import 'package:diabeatthis/features/meal_advisor/domain/models/meal_activity_windows.dart';
import 'package:diabeatthis/features/meal_advisor/domain/use_cases/get_meal_activity_advice_use_case.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_progress/meal_schedule_tile.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final language in ['pl', 'en']) {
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
      SharedPreferences.setMockInitialValues({});
      final database = DatabaseImpl(NativeDatabase.memory());
      final chat = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      addTearDown(chat.close);
      await loadFonts(tester);
      final pl = language == 'pl';
      final today = DateTime(2026, 10, 14);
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
      final readings = [
        for (var i = 0; i < 36; i++)
          Glucose(
            externalId: 'practice-preview-$i',
            source: GlucoseSource.cloud,
            date: today.add(Duration(hours: 15, minutes: -5 * i)),
            sgv: 128 + (i.isEven ? i : i - 2) ~/ 3,
            direction: 'Flat',
          ),
      ];

      Future<void> mount(
        Widget home, {
        TempTargetNotificationEvent? notice,
        MealDialogState? proposal,
        Meal? meal,
      }) async {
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
              timeNowProvider.overrideWithValue(AsyncData(clock.now())),
              dashboardWallClockProvider.overrideWithValue(clock.now),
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

      Widget plannedMeal(Meal meal, {bool opens = false}) => Builder(
        builder: (context) => MealScheduleTile(
          meal: meal,
          enabled: true,
          onOpen: opens
              ? () => showMealStatusDialog(context: context, meal: meal)
              : null,
        ),
      );

      Widget childPlan({bool openMeal = false}) => DashboardShell(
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
            const SizedBox(height: 12),
            Text(strings.dashboardPlannedMealsTitle),
            plannedMeal(before, opens: openMeal),
            plannedMeal(after, opens: openMeal),
            const SizedBox(height: 14),
            Text(strings.activityScheduleTitle),
            ActivityOccurrenceView(
              startedAt: startsAt.millisecondsSinceEpoch,
              durationMinutes: practice.durationMinutes,
              status: 'planned',
              recurring: true,
              name: practice.name,
            ),
          ],
        ),
      );

      await withClock(
        Clock.fixed(today.add(const Duration(hours: 15))),
        () async {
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
            await mount(childPlan(), notice: event);
            await save(asset, event.body);
          }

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
              onError: (error, stack) =>
                  Error.throwWithStackTrace(error, stack),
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
            await mount(childPlan(openMeal: true), proposal: state, meal: meal);
            await tester.tap(find.text(meal.name));
            await tester.pumpAndSettle();
            await save(asset, strings.mealActivityDoseProposal(percent));
          }
        },
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, skip: !enabled);
  }
}
