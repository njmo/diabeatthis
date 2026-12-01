import 'package:diabeatthis/common/app_mode/application_permissions.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/family_access_scope.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_activity_schedules.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/planning/activity_catalog_repository.dart';
import 'package:diabeatthis/common/planning/activity_schedule_edit_repository.dart';
import 'package:diabeatthis/core/domain/model/activity.dart';
import 'package:diabeatthis/core/drift/database_impl.dart'
    show ActivityScheduleData;
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_schedule_draft.dart';
import 'package:diabeatthis/features/activity/presentation/widgets/activity_schedule_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';
import '../planning/activity_catalog_reuse_test.dart'
    show RecordingCatalogFamily, RecordingCatalogRepository;
import '../presentation/caregiver_audit_fixture.dart';
import '../presentation/family_collection_fixtures.dart';

class RecordingScheduleEditRepository extends RecordingCatalogRepository
    implements ActivityScheduleEditRepository {
  ActivityScheduleData? rule;
  ActivityScheduleDraft? edited;
  int? duration;
  @override
  Future<void> updateSchedule(
    ActivityScheduleData rule,
    ActivityScheduleDraft schedule,
    int? duration,
  ) async {
    this.rule = rule;
    edited = schedule;
    this.duration = duration;
  }
}

const activity = Activity(
  id: 5,
  name: 'Training',
  percentagePre: 20,
  percentagePost: 30,
  durationMinutes: 43,
);

ActivityScheduleData scheduleRule(int validFrom) => ActivityScheduleData(
  id: 9,
  activityId: 5,
  weekdays: '1,3',
  startMinute: 1020,
  durationMinutes: 43,
  confirmationMode: 'before',
  previousDayMinute: 1140,
  validFrom: validFrom,
  enabled: true,
);

final parent = googleAccountProvider.overrideWith(
  (_) => Stream.value(
    const GoogleAccount(
      uid: 'parent',
      email: 'p@example.test',
      displayName: 'Parent',
    ),
  ),
);

RecordingCatalogFamily familyWithRule(CaregiverAuditFixture f) {
  final family = RecordingCatalogFamily(f);
  final now = DateTime.now().millisecondsSinceEpoch;
  family.rows['activitySchedules/9'] = {
    ...mirrorRow('activitySchedules', 9, {
      'activity_id': 5,
      'weekdays': '1,3',
      'start_minute': 1020,
      'duration_minutes': 43,
      'confirmation_mode': 'before',
      'previous_day_minute': 1140,
      'valid_from': now,
      'valid_until': null,
      'enabled': 1,
    }),
    'revision': 1,
  };
  return family;
}

Widget caregiverSchedules(RecordingCatalogFamily family) => ProviderScope(
  overrides: [
    parent,
    permissionsProvider.overrideWithValue(ApplicationPermissions.caregiver),
    databaseProvider.overrideWith((_) => throw StateError('No patient DB')),
  ],
  child: localizedMaterialApp(
    home: Scaffold(
      body: FamilyActivitySchedules(
        scope: FamilyAccessScope(family),
        activity: activity,
      ),
    ),
  ),
);

Future<void> save(WidgetTester tester) async {
  final lang = AppLocalizations.of(
    tester.element(find.byType(ActivityScheduleSheet)),
  );
  final button = find.widgetWithText(FilledButton, lang.settingsSave);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  for (final retried in [false, true]) {
    testWidgets('schedule sheet edits an existing rule through the source '
        'port, retried=$retried', (tester) async {
      final repository = RecordingScheduleEditRepository();
      final rule = scheduleRule(
        DateTime.now().subtract(const Duration(days: 30)).millisecondsSinceEpoch,
      );
      final draft = ActivityScheduleDraft(
        weekdays: {2, 4},
        startMinute: 600,
        confirmationMode: 'automatic',
        validFrom: DateTime.fromMillisecondsSinceEpoch(rule.validFrom),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activityCatalogRepositoryProvider.overrideWithValue(repository),
            databaseProvider.overrideWith(
              (_) => throw StateError('No patient DB'),
            ),
          ],
          child: localizedMaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showActivityScheduleSheet(
                  context,
                  activity,
                  rule: rule,
                  initialDraft: retried ? draft : null,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await save(tester);

      expect(repository.rule?.id, 9);
      expect(repository.schedule, isNull, reason: 'Not a new schedule');
      expect(repository.duration, 43);
      final edited = repository.edited!;
      expect(edited.weekdays, retried ? {2, 4} : {1, 3});
      expect(edited.startMinute, retried ? 600 : 1020);
      expect(edited.confirmationMode, retried ? 'automatic' : 'before');
      expect(find.byType(ActivityScheduleSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a pending schedule command hides caregiver edit and switch', (
    tester,
  ) async {
    final f = CaregiverAuditFixture();
    addTearDown(f.close);
    final family = familyWithRule(f);
    addTearDown(family.dispose);
    family.plans = [
      {
        'id': 'pending-edit',
        'type': 'updateActivitySchedule',
        'targetId': 9,
        'status': 'pending',
        'values': <String, dynamic>{},
      },
    ];
    await tester.pumpWidget(caregiverSchedules(family));
    await tester.pumpAndSettle();
    final lang = AppLocalizations.of(tester.element(find.byType(Scaffold)));
    expect(find.text(lang.activityScheduleEditFuture), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'caregiver submits a recurring rule edit without opening patient Drift',
    (tester) async {
      final f = CaregiverAuditFixture();
      addTearDown(f.close);
      final family = familyWithRule(f);
      addTearDown(family.dispose);
      await tester.pumpWidget(caregiverSchedules(family));
      await tester.pumpAndSettle();
      final lang = AppLocalizations.of(tester.element(find.byType(Scaffold)));
      await tester.tap(find.text(lang.activityScheduleEditFuture));
      await tester.pumpAndSettle();
      expect(find.byType(ActivityScheduleSheet), findsOneWidget);
      await save(tester);

      expect(family.submitted, 'updateActivitySchedule');
      final schedule = family.values!['schedule'] as Map;
      expect(schedule['weekdays'], [1, 3]);
      expect(schedule['startMinute'], 1020);
      expect(schedule['durationMinutes'], 43);
      expect(family.values!['effectiveFrom'], isA<int>());
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
