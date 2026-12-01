import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_activity_log_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_activity_card.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_planned_meal_card.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/presentation/day/day_history_content.dart';
import 'package:diabeatthis/core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/dashboard/presentation/screens/dashboard_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../common/history/day_statistics_nightscout.dart';
import '../../common/presentation/caregiver_audit_fixture.dart';
import '../../helpers/localized_material_app.dart';

void main() {
  testWidgets(
    'Day keeps Nightscout statistics without appending record lists or background sync bars',
    (tester) async {
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      final ns = DayStatisticsNightscout(DateUtils.dateOnly(DateTime.now()));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            googleAccountProvider.overrideWith(
              (ref) => Stream.value(const GoogleAccount(uid: 'parent')),
            ),
            applicationDeviceModeProvider.overrideWith(
              (ref) async => ApplicationDeviceMode.caregiver,
            ),
            authenticatedFamilyTransportProvider.overrideWithValue(
              fixture.transport,
            ),
            familyPlanningSessionProvider.overrideWith(
              (ref, _) => fixture.family,
            ),
            nightscoutRepositoryProvider.overrideWith((ref) async => ns),
            databaseProvider.overrideWith(
              (ref) => throw StateError('No patient DB'),
            ),
          ],
          child: localizedMaterialApp(home: const DashboardPage()),
        ),
      );
      await tester.pumpAndSettle();
      final lang = tester.element(find.byType(DashboardPage)).lang;
      await tester.tap(find.byTooltip(lang.dashboardDayTab));
      await tester.pumpAndSettle();
      expect(find.byType(DayHistoryContent), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -10000));
      await tester.pumpAndSettle();
      expect(find.byType(FamilyActivityLogCard), findsNothing);
      expect(find.byType(FamilyPlannedActivityCard), findsNothing);
      expect(find.byType(FamilyPlannedMealCard), findsNothing);
      fixture.family.busy = true;
      fixture.family.notifyListeners();
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(DayHistoryContent), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
