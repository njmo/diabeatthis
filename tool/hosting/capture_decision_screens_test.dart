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
import 'package:diabeatthis/common/family_sync/family_plan_submission_store.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/presentation/models/family_meal_details.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences.dart';
import 'package:diabeatthis/common/meal_advisor/meal_decision_preferences_provider.dart';
import 'package:diabeatthis/common/meal_advisor/presentation/remote/caregiver_meal_decision_invitation.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_controller.dart';
import 'package:diabeatthis/common/meal_advisor/remote/meal_decision_remote_request.dart';
import 'package:diabeatthis/common/presentation/details/meal_preview_controller.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_nightscout_snapshot.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_refresh_state.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_visible_state_provider.dart';
import 'package:diabeatthis/features/family_request/presentation/caregiver_meal_decision_sheet.dart';
import 'package:diabeatthis/features/family_request/presentation/child_meal_decision_sheet.dart';
import 'package:diabeatthis/features/family_request/presentation/family_request_form.dart';
import 'package:diabeatthis/features/meals/presentation/screens/meal_page_body.dart';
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
import 'capture_screens_test.dart' show seed, PreviewNightscout, demoNow;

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

class PreviewDecision extends MealDecisionRemoteController {
  PreviewDecision(this.uid, this.record);
  final String uid;
  final Map<String, dynamic> record;
  @override
  MealDecisionRemoteInbox build() => MealDecisionRemoteInbox(
    accountUid: uid,
    requests: [MealDecisionRemoteRequest(Map.of(record))],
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
    } else if (action != 'heartbeat') {
      throw StateError('Demo never executes treatment/decision actions');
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
      seed(data, pl);
      data.family.rows['meals/11']!.addAll({
        'mirrorId': 'demo-meal',
        'changeToken': 'demo-token',
        'consentRevision': 1,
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
      Future<void> open(String uid, Widget view) async {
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
                (_) => Stream.value(GoogleAccount(uid: uid)),
              ),
              familyFirestoreProvider.overrideWithValue(null),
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
              home: Scaffold(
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
                          builder: (_) => view,
                        ),
                        child: Text(strings.mealDecisionNotificationTitle),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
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
        await tester.tap(find.text(strings.mealDecisionNotificationDelegate));
        await tester.pumpAndSettle();
        await image('decision-delegate');
        await tester.tap(find.text(l('Opiekun 2', 'Caregiver 2')).last);
        await tester.pumpAndSettle();
        expect(record['claimedByUid'], 'parent2');
        await teardownView();
        await open(
          'parent2',
          const CaregiverMealDecisionSheet(requestId: 'demo-request'),
        );
        await image('decision-context');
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
      // Only a fictional schedule change, no insulin or glucose recommendation.
      record.addAll({
        'status': 'answered',
        'stage': 'decision',
        'response': {
          'caregiverUid': 'parent2',
          'caregiverName': l('Opiekun 2', 'Caregiver 2'),
          'decision': {
            'type': 'deferMeal',
            'minutes': 15,
            'message': l('Przerwa zacznie się później.', 'Break starts later.'),
          },
        },
      });
      await open(
        'parent2',
        const CaregiverMealDecisionSheet(requestId: 'demo-request'),
      );
      await image('decision-answered');
      await teardownView();
      await open(
        'child',
        ChildMealDecisionSheet(
          mealId: 11,
          mealName: mealName,
          initialRequestId: 'demo-request',
        ),
      );
      await image('decision-review');
      await teardownView();
    }, skip: !enabled);
  }
}
