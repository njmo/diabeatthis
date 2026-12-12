// Exercises the actual child/caregiver decision screens with a local,
// deterministic workflow store. No request is sent to a family or backend.
// ignore_for_file: depend_on_referenced_packages
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_firestore_provider.dart';
import 'package:diabeatthis/common/family/family_pairing_member.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family/family_status.dart';
import 'package:diabeatthis/common/family_sync/family_meal_history_reader.dart';
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/family_planning_view.dart';
import 'package:diabeatthis/common/family_sync/presentation/models/family_meal_details.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences_provider.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/meal_decision_activity_card.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/caregiver_meal_decision_invitation.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_request.dart';
import 'package:diabeatthis/common/platform/network_connection_provider.dart';
import 'package:diabeatthis/common/presentation/dashboard/dashboard_shell.dart';
import 'package:diabeatthis/common/presentation/details/meal_preview_controller.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/notifications/in_app/in_app_notification_center.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_nightscout_snapshot.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_refresh_state.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_visible_state_provider.dart';
import 'package:diabeatthis/features/caregiver/presentation/widgets/caregiver_nightscout_panel.dart';
import 'package:diabeatthis/features/dashboard/data/providers/dashboard_meals_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_local_store_provider.dart';
import 'package:diabeatthis/features/family_request/presentation/caregiver_meal_decision_sheet.dart';
import 'package:diabeatthis/features/family_request/presentation/child_meal_decision_sheet.dart';
import 'package:diabeatthis/features/family_request/presentation/family_request_form.dart';
import 'package:diabeatthis/features/meals/presentation/screens/meal_page_body.dart';
import 'package:drift/native.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_auth_platform_interface/src/pigeon/messages.pigeon.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/common/presentation/caregiver_audit_fixture.dart';
import 'capture_feature_screens_test.dart' show loadFonts;
import 'capture_screens_test.dart'
    show
        seed,
        PreviewNightscout,
        PreviewNotifications,
        PreviewPlanningPage,
        demoNow;

class PreviewAuth extends FirebaseAuthPlatform {
  String uid = 'parent';
  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) => this;
  @override
  UserPlatform? get currentUser => PreviewUser(this, uid);
}

class PreviewMultiFactor extends MultiFactorPlatform {
  PreviewMultiFactor(super.auth);
}

class PreviewUser extends UserPlatform {
  PreviewUser(FirebaseAuthPlatform auth, String uid)
    : super(
        auth,
        PreviewMultiFactor(auth),
        InternalUserDetails(
          userInfo: InternalUserInfo(
            uid: uid,
            isAnonymous: false,
            isEmailVerified: true,
          ),
          providerData: [],
        ),
      );
}

class PreviewFamily extends FamilyPlanningController {
  PreviewFamily(String uid, CaregiverAuditFixture source)
    : super(() => uid, FamilyPlanSubmissionStore(source.db)) {
    this.uid = uid;
    owner = 'child';
    this.source = 'child-source';
    complete = true;
    rows.addAll(source.family.rows);
  }
  @override
  Future<void> refreshAndWait({
    void Function(String, int)? timing,
    bool mirrorOnly = false,
  }) async {}
}

// The local demo freezes the historical meal context. Keep the workflow
// countdown in that same clock while leaving production request logic intact.
class PreviewDecisionRequest extends MealDecisionRemoteRequest {
  const PreviewDecisionRequest(super.data);

  @override
  DateTime get deadline => clock.now() == demoNow
      ? demoNow.add(const Duration(minutes: 4))
      : super.deadline;

  @override
  bool get expired =>
      status == 'expired' ||
      (status != 'accepted' &&
          status != 'accepting' &&
          !clock.now().isBefore(deadline));

  @override
  bool timedOutAt(DateTime time) =>
      super.timedOutAt(clock.now() == demoNow ? demoNow : time);
}

class PreviewDecision extends MealDecisionRemoteController {
  PreviewDecision(this.uid, this.record);
  final String uid;
  final Map<String, dynamic> record;
  @override
  MealDecisionRemoteInbox build() => MealDecisionRemoteInbox(
    accountUid: uid,
    requests: [PreviewDecisionRequest(Map.of(record))],
    authoritative: true,
  );
  @override
  Future<void> refresh() async {
    state = build();
  }

  @override
  Future<Map<String, dynamic>> execute(
    String action,
    Map<String, Object?> payload, {
    bool refresh = true,
  }) async {
    if (action == 'claim' || action == 'delegate') {
      final owner = action == 'claim' ? uid : payload['caregiverUid'] as String;
      final member = (record['members'] as List).cast<Map>().firstWhere(
        (m) => m['uid'] == owner,
      );
      record.addAll({
        'claimedByUid': owner,
        'claimedByName': member['displayName'],
        'claimAvailable': false,
        'presentUntil': DateTime.now()
            .add(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
        'stage': 'context',
      });
    } else if (action == 'respond') {
      final decision = payload['decision']! as Map;
      if (decision['type'] != 'insulinThenWait' || decision['minutes'] != 15) {
        throw StateError('Unexpected decision in the offline preview');
      }
      record.addAll({
        'status': 'answered',
        'stage': 'decision',
        'response': {
          'caregiverUid': uid,
          'caregiverName': record['claimedByName'],
          'decision': decision,
        },
      });
    } else if (action != 'heartbeat') {
      throw StateError('Unsupported local preview action: $action');
    }
    state = build();
    return {};
  }
}

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  if (enabled) {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupFirebaseCoreMocks();
  }
  final auth = PreviewAuth();
  if (enabled) FirebaseAuthPlatform.instance = auth;
  for (final lang in ['pl', 'en']) {
    testWidgets('decision handover $lang', (tester) async {
      final pl = lang == 'pl';
      String l(String a, String b) => pl ? a : b;
      final strings = lookupAppLocalizations(Locale(lang));
      LanguageStrings.setSelectedLocale(Locale(lang));
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      final data = CaregiverAuditFixture();
      addTearDown(data.close);
      final chat = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(chat.close);
      seed(data, pl);
      data.family.rows['meals/11']!.addAll({
        'mirrorId': 'demo-meal',
        'changeToken': 'demo-token',
        'consentRevision': 1,
      });
      final peEnd = demoNow.subtract(const Duration(minutes: 50));
      final peLog =
          data.family.rows['activityLogs/41']!['payload']
              as Map<String, dynamic>;
      peLog.addAll({
        'started_at': peEnd
            .subtract(const Duration(minutes: 45))
            .millisecondsSinceEpoch,
        'ended_at': peEnd.millisecondsSinceEpoch,
        'summarized_at': peEnd.millisecondsSinceEpoch,
        'updated_at': peEnd.millisecondsSinceEpoch,
      });
      final mealName = l('Kanapki do szkoły', 'School lunchbox');
      final record = <String, dynamic>{
        'id': 'demo-request',
        'mealId': '11',
        'ownerUid': 'child',
        'sourceId': 'child-source',
        'mealName': mealName,
        'mealMirrorId': 'demo-meal',
        'mealChangeToken': 'demo-token',
        'mirrorConsentRevision': 1,
        'requestStorage': 'sdk',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
        'deadline': DateTime.now()
            .add(const Duration(minutes: 4))
            .millisecondsSinceEpoch,
        'status': 'waiting',
        'members': [
          {
            'uid': 'parent',
            'displayName': l('Opiekun 1', 'Caregiver 1'),
            'status': 'available',
            'enabled': true,
          },
          {
            'uid': 'parent2',
            'displayName': l('Opiekun 2', 'Caregiver 2'),
            'status': 'available',
            'enabled': true,
          },
        ],
      };
      final key = GlobalKey();
      final ns = PreviewNightscout();
      final readings = await ns.fetchGlucoseBetween(
        demoNow.subtract(const Duration(hours: 3)),
        demoNow,
      );
      final background = FamilyMealDetails(
        data.family.rows.values.toList(),
      ).build(11, 'portion', includePlannedPreview: true)!;
      Future<void> open(String uid, Widget? sheet) async {
        auth.uid = uid;
        final family = PreviewFamily(uid, data);
        addTearDown(family.dispose);
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              applicationDeviceModeProvider.overrideWith(
                (_) async => uid == 'child'
                    ? ApplicationDeviceMode.patient
                    : ApplicationDeviceMode.caregiver,
              ),
              googleAccountProvider.overrideWith(
                (_) => Stream.value(
                  GoogleAccount(
                    uid: uid,
                    displayName: l('Opiekun', 'Caregiver'),
                  ),
                ),
              ),
              networkConnectionProvider.overrideWith((_) => Stream.value([])),
              familyChatLocalStoreProvider.overrideWithValue(chat),
              inAppNotificationCenterProvider.overrideWith(
                PreviewNotifications.new,
              ),
              timeNowProvider.overrideWith((_) => Stream.value(demoNow)),
              dashboardMealsProvider.overrideWith(
                (_) => Stream.value(
                  familyPlanningMeals(
                    family.rows.values,
                    dashboardDay: demoNow,
                    newestFirst: false,
                  ),
                ),
              ),
              familyFirestoreProvider.overrideWithValue(null),
              authenticatedFamilyTransportProvider.overrideWithValue(
                data.transport,
              ),
              secureFamilyStatusProvider.overrideWith(
                (_, _) => Stream.value(
                  FamilyStatus(
                    members: [
                      FamilyPairingMember(
                        id: 'child',
                        displayName: l('Dziecko', 'Child'),
                        role: FamilyMemberRole.child,
                        invitationId: 'demo',
                      ),
                    ],
                  ),
                ),
              ),
              mealDecisionRemoteControllerProvider.overrideWith(
                () => PreviewDecision(uid, record),
              ),
              mealDecisionPreferencesProvider.overrideWithValue(
                const MealDecisionPreferences(
                  method: MealDecisionMethod.caregiver,
                ),
              ),
              familyDecisionMealSessionProvider.overrideWith((_, _) => family),
              familyPlanningSessionProvider.overrideWith((_, _) => family),
              databaseProvider.overrideWithValue(data.db),
              nightscoutRepositoryProvider.overrideWith((_) async => ns),
              caregiverVisibleStateProvider.overrideWithValue(
                CaregiverRefreshState(
                  lastSuccess: demoNow,
                  snapshot: CaregiverNightscoutSnapshot(
                    glucose: readings,
                    targetFetched: true,
                    hasFailures: false,
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(lang),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: applicationThemeData(
                textTheme: ThemeData(
                  fontFamily: 'Roboto',
                ).textTheme.apply(fontFamily: 'Roboto'),
              ),
              builder: (_, child) => RepaintBoundary(
                key: key,
                child: ApplicationBackdrop(child: child!),
              ),
              home: sheet == null
                  ? DashboardShell(
                      destination: 0,
                      category: 0,
                      onDestination: (_) {},
                      onCategory: (_) {},
                      actions: const DashboardFAB(),
                      body: PreviewPlanningPage(
                        view: FamilyPlanningView.home,
                        headerBuilder: (busy, failed, ready) =>
                            const CaregiverNightscoutPanel(syncReady: true),
                      ),
                    )
                  : Scaffold(
                      appBar: AppBar(
                        title: Text(l('Szczegóły posiłku', 'Meal details')),
                      ),
                      body: Builder(
                        builder: (context) => Column(
                          children: [
                            Expanded(
                              child: MealPageBody.controlled(
                                controller: MealPreviewController(background),
                              ),
                            ),
                            FilledButton(
                              onPressed: () => showFamilyRequestSheet<void>(
                                context,
                                requireExplicitClose: true,
                                builder: (_) => sheet,
                              ),
                              child: Text(
                                strings.mealDecisionNotificationTitle,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (sheet == null) return;
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            strings.mealDecisionNotificationTitle,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
      }

      Future<void> image(String name) async {
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 2);
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          await File(
            'hosting/public/screens/$lang/$name.png',
          ).writeAsBytes(data.buffer.asUint8List());
          image.dispose();
        });
      }

      Future<void> teardownView() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      await open(
        'child',
        ChildMealDecisionSheet(
          mealId: 11,
          mealName: mealName,
          initialRequestId: 'demo-request',
        ),
      );
      await image('decision-wait');
      await teardownView();
      await open(
        'parent',
        const CaregiverMealDecisionInvitation(requestId: 'demo-request'),
      );
      await image('decision-invite');
      await tester.tap(find.text(strings.mealDecisionInvitationAccept));
      await tester.pumpAndSettle();
      expect(record['claimedByUid'], 'parent');
      await teardownView();
      await withClock(Clock.fixed(demoNow), () async {
        await open(
          'parent',
          const CaregiverMealDecisionSheet(requestId: 'demo-request'),
        );
        expect(find.text(strings.mealDecisionRemoteNext), findsOneWidget);
        await Scrollable.ensureVisible(
          tester.element(find.byType(MealDecisionActivityCard)),
          alignment: .1,
        );
        await tester.pumpAndSettle();
        expect(find.text(l('WF', 'PE class')).hitTestable(), findsOneWidget);
        await image('decision-context');

        final previousMeals = find.widgetWithText(
          ExpansionTile,
          strings.mealDecisionContextSameNameMeals,
        );
        await tester.ensureVisible(previousMeals);
        await tester.tap(previousMeals);
        await tester.pumpAndSettle();
        final previousMeal = find.descendant(
          of: previousMeals,
          matching: find.widgetWithText(ListTile, mealName),
        );
        await Scrollable.ensureVisible(
          tester.element(previousMeal),
          alignment: .88,
        );
        await tester.pumpAndSettle();
        expect(previousMeal.hitTestable(), findsOneWidget);
        await image('decision-context-history');
        // Review the actual context and proceed into the caregiver's proposal
        // composer and save the fictional reply to the local test inbox.
        final next = find.text(strings.mealDecisionRemoteNext);
        await tester.ensureVisible(next);
        await tester.tap(next);
        await tester.pumpAndSettle();
        final wait = find.text(strings.manualMealInsulinWaitEat);
        await tester.ensureVisible(wait);
        await tester.tap(wait);
        await tester.pumpAndSettle();
        final minutes = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == strings.mealDecisionRemoteMinutes,
        );
        await tester.ensureVisible(minutes);
        await tester.enterText(minutes, '15');
        final message = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == strings.mealDecisionRemoteMessage,
        );
        await tester.ensureVisible(message);
        await tester.enterText(
          message,
          l(
            'Daj znać, kiedy zaczniesz jeść.',
            'Let me know when you start eating.',
          ),
        );
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final send = find.text(strings.mealDecisionRemoteSend);
        expect(send, findsOneWidget);
        await image('decision-compose');
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(record['status'], 'answered');
        await teardownView();
      });
      await withClock(Clock.fixed(demoNow), () async {
        await open('parent', null);
        expect(find.byType(DashboardShell), findsOneWidget);
        final answered = find.text(strings.mealDecisionStatusAnswered);
        expect(answered, findsOneWidget);
        await Scrollable.ensureVisible(
          tester.element(answered),
          alignment: .58,
        );
        await tester.pumpAndSettle();
        await image('decision-answered');
        await teardownView();
      });
      await open(
        'child',
        ChildMealDecisionSheet(
          mealId: 11,
          mealName: mealName,
          initialRequestId: 'demo-request',
        ),
      );
      expect(find.text(strings.mealDecisionAnswerTitle), findsOneWidget);
      await image('decision-review');
      await teardownView();

      // Capture handover as a distinct scenario from the same waiting state.
      record
        ..remove('response')
        ..addAll({'status': 'waiting', 'stage': 'context'});
      await withClock(Clock.fixed(demoNow), () async {
        await open(
          'parent',
          const CaregiverMealDecisionSheet(requestId: 'demo-request'),
        );
        await tester.tap(find.text(strings.mealDecisionNotificationDelegate));
        await tester.pumpAndSettle();
        await image('decision-delegate');
        await tester.tap(find.text(l('Opiekun 2', 'Caregiver 2')).last);
        await tester.pumpAndSettle();
        expect(record['claimedByUid'], 'parent2');
        await teardownView();
      });
      await open(
        'child',
        ChildMealDecisionSheet(
          mealId: 11,
          mealName: mealName,
          initialRequestId: 'demo-request',
        ),
      );
      await image('decision-taken');
      await teardownView();
    }, skip: !enabled);
  }
}
