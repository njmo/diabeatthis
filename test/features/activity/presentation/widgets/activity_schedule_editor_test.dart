import 'package:diabeatthis/common/planning/activity_schedule_values.dart';
import 'package:diabeatthis/features/activity/data/drafts/activity_schedule_draft.dart';
import 'package:diabeatthis/features/activity/presentation/widgets/activity_schedule_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../helpers/localized_material_app.dart';

void main() {
  testWidgets('family schedule calendars enforce the validation horizons', (
    tester,
  ) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final schedule = ActivityScheduleDraft(
      validFrom: today.add(const Duration(days: 800)),
      validUntil: today.add(const Duration(days: 801)),
    );
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ActivityScheduleEditor(
              value: schedule,
              cloud: true,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );

    final calendarButtons = find.byIcon(Icons.event);
    final start = calendarButtons.first;
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    final dialog = find.byType(DatePickerDialog);
    final startLimit = DateUtils.dateOnly(
      DateTime.now().add(activityCloudStartHorizon),
    );
    expect(tester.widget<DatePickerDialog>(dialog).lastDate, startLimit);
    expect(tester.widget<DatePickerDialog>(dialog).initialDate, startLimit);
    Navigator.of(tester.element(dialog)).pop();
    await tester.pumpAndSettle();

    final end = calendarButtons.last;
    await tester.ensureVisible(end);
    await tester.tap(end);
    await tester.pumpAndSettle();
    final endLimit = DateUtils.dateOnly(
      DateTime.now().add(activityCloudEndHorizon),
    );
    expect(tester.widget<DatePickerDialog>(dialog).lastDate, endLimit);
    expect(tester.widget<DatePickerDialog>(dialog).initialDate, endLimit);
  });
}
