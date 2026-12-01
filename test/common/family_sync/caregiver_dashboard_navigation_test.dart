import 'dart:async';

import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_join_request.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family/family_status.dart';
import 'package:diabeatthis/common/family_sync/family_planning_controller.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/family_planning_view.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_activity_plan_form.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planning_page.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_refresh_state.dart';
import 'package:diabeatthis/features/caregiver/data/caregiver_visible_state_provider.dart';
import 'package:diabeatthis/features/dashboard/data/providers/time_now_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/screens/dashboard_page.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_bottom_bar.dart';
import 'package:diabeatthis/features/dashboard/presentation/widgets/dashboard_fab.dart';
import 'package:diabeatthis/features/day_analysis/presentation/widgets/today_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../history/day_statistics_nightscout.dart';
import '../presentation/caregiver_audit_fixture.dart';

void main() {
  testWidgets(
    'caregiver shares patient navigation and FAB while retaining family data',
    (tester) async {
      final familyUpdates = StreamController<FamilyStatus>();
      addTearDown(familyUpdates.close);
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      var fullReads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            applicationDeviceModeProvider.overrideWith(
              (ref) async => ApplicationDeviceMode.caregiver,
            ),
            nightscoutRepositoryProvider.overrideWith(
              (ref) async => DayStatisticsNightscout(DateTime(2026, 11, 6)),
            ),
            databaseProvider.overrideWithValue(fixture.db),
            googleAccountProvider.overrideWith(
              (ref) => Stream.value(
                const GoogleAccount(uid: 'parent', displayName: 'Parent'),
              ),
            ),
            secureFamilyStatusProvider(
              'parent',
            ).overrideWith((ref) => familyUpdates.stream),
            familyPlanningSessionProvider((
              uid: 'parent',
              home: false,
              mealId: null,
              context: false,
            )).overrideWith((ref) {
              final session = FamilyPlanningController(
                () => fixture.uid,
                fixture.family.submissions,
                readMirror:
                    ({
                      required account,
                      required view,
                      required after,
                      required previousOwner,
                      required previousSource,
                    }) async {
                      fullReads++;
                      return {
                        'ownerUid': 'child',
                        'sourceId': 'child-source',
                        'records': fixture.family.rows.values.toList(),
                      };
                    },
                readPlanStatuses:
                    ({
                      required account,
                      required owner,
                      required source,
                    }) async => {
                      'ownerUid': owner,
                      'sourceId': source,
                      'plans': [],
                    },
              );
              ref.onDispose(session.dispose);
              return session;
            }),
            caregiverVisibleStateProvider.overrideWithValue(
              const CaregiverRefreshState(),
            ),
            timeNowProvider.overrideWith(
              (ref) => Stream.value(DateTime(2026, 11, 6)),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const DashboardPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final lang = AppLocalizations.of(
        tester.element(find.byType(DashboardPage)),
      );
      expect(find.byType(DashboardBottomBar), findsOneWidget);
      expect(find.byType(DashboardFAB), findsOneWidget);
      expect(find.text(lang.familyApprovalTitle), findsNothing);
      familyUpdates.add(
        const FamilyStatus(
          pending: FamilyJoinRequest(id: 'invite', displayName: 'Parent 2'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(lang.familyApprovalTitle), findsOneWidget);
      expect(find.text(lang.familyManageAction), findsOneWidget);
      familyUpdates.add(const FamilyStatus());
      await tester.pumpAndSettle();
      expect(find.text(lang.familyApprovalTitle), findsNothing);
      await tester.tap(find.byTooltip(lang.dashboardDayTab));
      await tester.pumpAndSettle();
      expect(find.byType(TodayPage), findsOneWidget);
      expect(find.byType(FamilyPlanningPage), findsNothing);
      final previousDay = DateTime(2026, 11, 5);
      tester.widget<TodayPage>(find.byType(TodayPage)).onDateSelected!(
        previousDay,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(lang.dashboardHistoryTab));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(lang.dashboardDayTab));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TodayPage>(find.byType(TodayPage)).initialDate,
        previousDay,
      );
      await tester.tap(find.byTooltip(lang.dashboardHistoryTab));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FamilyPlanningPage>(find.byType(FamilyPlanningPage)).view,
        FamilyPlanningView.meals,
      );
      final beforeAction = fullReads;
      tester.widget<DashboardFAB>(find.byType(DashboardFAB)).submitActivity!();
      await tester.pumpAndSettle();
      expect(find.byType(FamilyActivityPlanForm), findsOneWidget);
      expect(fullReads, greaterThan(beforeAction));
      Navigator.of(tester.element(find.byType(FamilyActivityPlanForm))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(lang.managementActivitiesTab));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FamilyPlanningPage>(find.byType(FamilyPlanningPage)).view,
        FamilyPlanningView.activities,
      );
      await tester.tap(find.byTooltip(lang.dashboardCatalogTab));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FamilyPlanningPage>(find.byType(FamilyPlanningPage)).view,
        FamilyPlanningView.ingredients,
      );
      await tester.tap(find.byTooltip(lang.managementActivitiesTab));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FamilyPlanningPage>(find.byType(FamilyPlanningPage)).view,
        FamilyPlanningView.activityCatalog,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
