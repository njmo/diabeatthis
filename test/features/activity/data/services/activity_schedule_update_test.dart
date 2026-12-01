import 'package:clock/clock.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/features/activity/data/services/activity_schedule_service.dart';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DatabaseImpl db;
  late ActivityScheduleService service;
  late List<int> cancelled;
  // Monday 26 October 2026 and Wednesday 28 October 2026.
  final monday = DateTime(2026, 10, 26, 6);
  final wednesday = DateTime(2026, 10, 28, 6);

  setUp(() async {
    db = DatabaseImpl(NativeDatabase.memory());
    cancelled = [];
    service = ActivityScheduleService(
      db,
      cancelConfirmation: (id) async => cancelled.add(id),
    );
    await db
        .into(db.activity)
        .insert(
          ActivityCompanion.insert(
            name: 'PE',
            percentagePre: 0,
            percentagePost: 0,
          ),
        );
    await withClock(
      Clock.fixed(monday),
      () => service.save(
        activityId: 1,
        weekdays: {1, 3},
        startMinute: 8 * 60,
        durationMinutes: 45,
        mode: 'before',
        validFrom: DateTime(2026, 10, 26),
      ),
    );
  });
  tearDown(() => db.close());

  Future<ActivityScheduleData> rule() =>
      db.select(db.activitySchedule).getSingle();
  Future<List<ActivityOccurrenceData>> occurrences() =>
      (db.select(db.activityOccurrence)
            ..orderBy([(r) => OrderingTerm.asc(r.startedAt)]))
          .get();

  Future<List<int>> update({Set<int> weekdays = const {5}}) => service.update(
    1,
    weekdays: weekdays,
    startMinute: 9 * 60,
    durationMinutes: 30,
    mode: 'automatic',
    validFrom: DateTime(2026, 10, 26),
  );

  test(
    'edit replaces future sessions and retains started history',
    () => withClock(Clock.fixed(wednesday), () async {
      final before = await occurrences();
      final past = before.singleWhere(
        (r) => r.startedAt == DateTime(2026, 10, 26, 8).millisecondsSinceEpoch,
      );
      final future = before
          .where((r) => r.startedAt > wednesday.millisecondsSinceEpoch)
          .toList();
      final reservation = await service.confirm(future.first.id);
      expect(reservation, isNotNull);

      final removed = await update();

      expect(removed, unorderedEquals(future.map((r) => r.id)));
      expect(cancelled, unorderedEquals(removed));
      final after = await occurrences();
      expect(after.map((r) => r.id), contains(past.id));
      final regenerated = after.where(
        (r) => r.startedAt > wednesday.millisecondsSinceEpoch,
      );
      expect(regenerated, isNotEmpty);
      for (final row in regenerated) {
        final start = DateTime.fromMillisecondsSinceEpoch(row.startedAt);
        expect(start.weekday, DateTime.friday);
        expect(start.hour, 9);
        expect(row.durationMinutes, 30);
        expect(row.confirmationMode, 'automatic');
      }
      expect(
        await db.activityDao.getActivityLogByIdOrNull(reservation!),
        isNull,
      );
      final saved = await rule();
      expect(saved.weekdays, '5');
      expect(saved.startMinute, 9 * 60);
      expect(saved.durationMinutes, 30);
      expect(saved.enabled, isTrue);
    }),
  );

  test(
    'editing a disabled rule keeps it disabled without new sessions',
    () => withClock(Clock.fixed(wednesday), () async {
      await service.setEnabled(await rule(), false);
      final before = await occurrences();

      await update();

      final saved = await rule();
      expect(saved.enabled, isFalse);
      expect(saved.weekdays, '5');
      expect(
        (await occurrences()).map((r) => r.id),
        before.map((r) => r.id),
      );
    }),
  );

  test(
    'invalid edit leaves the rule and its sessions unchanged',
    () => withClock(Clock.fixed(wednesday), () async {
      final before = await occurrences();
      await expectLater(update(weekdays: const {}), throwsArgumentError);
      expect((await rule()).weekdays, '1,3');
      expect(
        (await occurrences()).map((r) => r.id),
        before.map((r) => r.id),
      );
      expect(cancelled, isEmpty);
    }),
  );

  test('editing a missing rule fails', () async {
    await expectLater(
      service.update(
        99,
        weekdays: {1},
        startMinute: 60,
        durationMinutes: null,
        mode: 'before',
        validFrom: DateTime(2026, 10, 26),
      ),
      throwsStateError,
    );
  });
}
