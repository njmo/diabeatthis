import 'dart:async';

import 'package:clock/clock.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:diabeatthis/core/data_sources/local_mirror/repositories/local_repository_mirroring.dart';
import 'package:diabeatthis/core/data_sources/local_mirror/services/local_mirror_writer.dart';
import 'package:diabeatthis/core/domain/model/bolus_calculator_result.dart';
import 'package:diabeatthis/core/domain/model/bolus_wizard.dart' as domain;
import 'package:diabeatthis/core/domain/model/correction_bolus.dart' as domain;
import 'package:diabeatthis/core/domain/model/device_status.dart' as domain;
import 'package:diabeatthis/core/domain/model/extended_carb.dart' as domain;
import 'package:diabeatthis/core/domain/model/glucose.dart' as domain;
import 'package:diabeatthis/core/domain/model/manual_bolus.dart' as domain;
import 'package:diabeatthis/core/domain/model/temporary_target.dart' as domain;
import 'package:diabeatthis/core/domain/model/treat.dart' as domain;
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/device_status_factory.dart';

void main() {
  late DatabaseImpl db;
  late LocalMirrorWriter writer;

  setUp(() {
    db = DatabaseImpl(NativeDatabase.memory());
    writer = LocalMirrorWriter(db.localMirrorDao);
  });

  tearDown(() async {
    await db.close();
  });

  test('an old history response cannot restore invalidated eCarbs', () async {
    final time = DateTime.utc(2026, 1, 1, 12);
    final entry = domain.ExtendedCarb(
      externalId: 'entry',
      createdAt: time,
      carbs: 10,
      duration: const Duration(hours: 1).inMilliseconds,
    );
    final response = Completer<List<domain.ExtendedCarb>>();
    final stale = withClock(
      Clock.fixed(time),
      () => LocalRepositoryMirroring(writer).normalizedTreatments(
        read: () => response.future,
        source: TreatmentsSource.aaps,
        operation: 'history',
      ),
    );
    await withClock(
      Clock.fixed(time.add(const Duration(seconds: 1))),
      () => writer.mirrorTreatments([
        entry.copyWith(isValid: false),
      ], TreatmentsSource.aaps),
    );
    response.complete([entry]);
    expect(await stale, isEmpty);
    expect(
      await db.localMirrorDao.getExtendedCarbsBetween(time, time),
      isEmpty,
    );
    await withClock(
      Clock.fixed(time.add(const Duration(seconds: 2))),
      () => writer.mirrorTreatments([entry], TreatmentsSource.aaps),
    );
    expect(
      (await db.localMirrorDao.getExtendedCarbsBetween(
        time,
        time,
      )).single.isValid,
      isTrue,
    );
  });

  test('mirrors glucose readings into local storage', () async {
    final date = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorGlucose([
      domain.Glucose(
        externalId: null,
        source: domain.GlucoseSource.cloud,
        date: date,
        sgv: 120,
        direction: 'Flat',
      ),
      domain.Glucose(
        externalId: null,
        source: domain.GlucoseSource.cloud,
        date: date,
        sgv: 120,
        direction: 'FortyFiveUp',
      ),
    ]);

    final readings = await db.localMirrorDao.getGlucoseReadingsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(2000),
    );

    expect(readings, hasLength(1));
    expect(readings.single.source, BgSource.cloud.storageValue);
    expect(readings.single.sgv, 120);
    expect(readings.single.direction, 'FortyFiveUp');
  });

  test('mirrors treatments with stable external ids', () async {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorTreatments([
      domain.BolusWizard(
        nightscoutObjectId: 'meal-1',
        createdAt: createdAt,
        date: createdAt,
        glucose: 100,
        units: 'mg/dl',
        notes: null,
        calculatorResult: _testBolusCalculatorResult(
          carbs: 30,
          totalInsulin: 2.5,
        ),
      ),
      domain.TemporaryTarget(
        nightscoutId: 'target-1',
        createdAt: createdAt.add(const Duration(minutes: 5)),
        durationInMiliseconds: 1800000,
        duration: 30,
        targetBottom: 90,
        targetTop: 120,
      ),
      domain.CorrectionBolus(
        externalId: 'correction-1',
        createdAt: createdAt.add(const Duration(minutes: 6)),
        insulin: 0.7,
      ),
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt.add(const Duration(minutes: 7)),
        insulin: 1.2,
      ),
      domain.Treat(
        externalId: 'treat-1',
        createdAt: createdAt.add(const Duration(minutes: 8)),
        carbs: 15,
      ),
      domain.ExtendedCarb(
        externalId: 'extended-carb-1',
        createdAt: createdAt.add(const Duration(minutes: 9)),
        carbs: 18,
        duration: const Duration(minutes: 90).inMilliseconds,
      ),
    ], TreatmentsSource.cloud);

    final bolusWizards = await db.localMirrorDao.getBolusWizardsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(400000),
    );
    final temporaryTargets = await db.localMirrorDao.getTemporaryTargetsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(400000),
    );
    final correctionBoluses = await db.localMirrorDao
        .getCorrectionBolusesBetween(
          DateTime.fromMillisecondsSinceEpoch(0),
          DateTime.fromMillisecondsSinceEpoch(500000),
        );
    final manualBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(600000),
    );
    final treats = await db.localMirrorDao.getTreatsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(600000),
    );
    final extendedCarbs = await db.localMirrorDao.getExtendedCarbsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(700000),
    );

    expect(bolusWizards, hasLength(1));
    final bolusWizard = bolusWizards.single;
    expect(bolusWizard.nightscoutId, 'meal-1');
    expect(bolusWizard.externalId, 'meal-1');
    expect(bolusWizard.carbs, 30);
    expect(bolusWizard.insulin, 2.5);

    expect(temporaryTargets, hasLength(1));
    final temporaryTarget = temporaryTargets.single;
    expect(temporaryTarget.nightscoutId, 'target-1');
    expect(temporaryTarget.externalId, 'target-1');
    expect(temporaryTarget.targetBottom, 90);
    expect(temporaryTarget.targetTop, 120);

    expect(correctionBoluses, hasLength(1));
    expect(correctionBoluses.single.externalId, 'correction-1');
    expect(
      correctionBoluses.single.source,
      TreatmentsSource.cloud.storageValue,
    );
    expect(correctionBoluses.single.insulin, 0.7);

    expect(manualBoluses, hasLength(1));
    expect(manualBoluses.single.externalId, 'manual-1');
    expect(manualBoluses.single.insulin, 1.2);

    expect(treats, hasLength(1));
    expect(treats.single.externalId, 'treat-1');
    expect(treats.single.carbs, 15);

    expect(extendedCarbs, hasLength(1));
    expect(extendedCarbs.single.externalId, 'extended-carb-1');
    expect(extendedCarbs.single.carbs, 18);
    expect(extendedCarbs.single.durationMinutes, 90);
  });

  test('mirrors AAPS treatments with external ids', () async {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorTreatments([
      domain.TemporaryTarget(
        nightscoutId: 'target-1',
        createdAt: createdAt,
        durationInMiliseconds: 1800000,
        duration: 30,
        targetBottom: 90,
        targetTop: 120,
      ),
      domain.BolusWizard(
        nightscoutObjectId: 'wizard-1',
        createdAt: createdAt.add(const Duration(minutes: 1)),
        date: createdAt.add(const Duration(minutes: 1)),
        glucose: 100,
        units: 'mg/dl',
        notes: null,
        calculatorResult: _testBolusCalculatorResult(
          carbs: 30,
          totalInsulin: 2.5,
        ),
      ),
    ], TreatmentsSource.aaps);

    final temporaryTargets = await db.localMirrorDao.getTemporaryTargetsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(120000),
    );
    final bolusWizards = await db.localMirrorDao.getBolusWizardsBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(120000),
    );

    expect(temporaryTargets.single.externalId, 'target-1');
    expect(bolusWizards.single.externalId, 'wizard-1');
  });

  test('removes invalidated AAPS treatments by created date', () async {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
      ),
    ], TreatmentsSource.aaps);
    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt.add(const Duration(minutes: 1)),
        insulin: 1.2,
      ),
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt.add(const Duration(minutes: 2)),
        insulin: 1.4,
      ),
    ], TreatmentsSource.cloud);
    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt.add(const Duration(minutes: 2)),
        insulin: 1.4,
      ),
    ], TreatmentsSource.aaps);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
        isValid: false,
      ),
    ], TreatmentsSource.aaps);

    final aapsBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(120000),
      source: TreatmentsSource.aaps.storageValue,
    );
    final laterAapsBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(120000),
      DateTime.fromMillisecondsSinceEpoch(180000),
      source: TreatmentsSource.aaps.storageValue,
    );
    final cloudBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(180000),
      source: TreatmentsSource.cloud.storageValue,
    );

    expect(aapsBoluses, isEmpty);
    expect(laterAapsBoluses, hasLength(1));
    expect(cloudBoluses, hasLength(1));
  });

  test('removes invalid treatment while mirroring treatment list', () async {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
      ),
    ], TreatmentsSource.aaps);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
        isValid: false,
      ),
    ], TreatmentsSource.aaps);

    final manualBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(2000),
      source: TreatmentsSource.aaps.storageValue,
    );

    expect(manualBoluses, isEmpty);
  });

  test('removes previous cloud treatment after switching to AAPS', () async {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
      ),
    ], TreatmentsSource.cloud);

    await writer.mirrorTreatments([
      domain.ManualBolus(
        externalId: 'manual-1',
        createdAt: createdAt,
        insulin: 1.2,
        isValid: false,
      ),
    ], TreatmentsSource.aaps);

    final manualBoluses = await db.localMirrorDao.getManualBolusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(2000),
    );

    expect(manualBoluses, isEmpty);
  });

  test(
    'removes invalidated AAPS treatments by created date fallback',
    () async {
      final createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

      await writer.mirrorTreatments([
        domain.Treat(externalId: null, createdAt: createdAt, carbs: 12),
      ], TreatmentsSource.aaps);

      await writer.mirrorTreatments([
        domain.Treat(
          externalId: null,
          createdAt: createdAt,
          carbs: 12,
          isValid: false,
        ),
      ], TreatmentsSource.aaps);

      final treats = await db.localMirrorDao.getTreatsBetween(
        DateTime.fromMillisecondsSinceEpoch(0),
        DateTime.fromMillisecondsSinceEpoch(2000),
        source: TreatmentsSource.aaps.storageValue,
      );

      expect(treats, isEmpty);
    },
  );

  test('mirrors device statuses into local storage', () async {
    final date = DateTime.fromMillisecondsSinceEpoch(1000);

    await writer.mirrorDeviceStatuses([
      testDeviceStatus(date: date, iob: 1.2, cob: 10, tick: '+1', bg: 110),
      testDeviceStatus(
        externalId: 'status-1',
        source: domain.DeviceStatusSource.aaps,
        date: date,
        iob: 1.4,
        basalIob: -0.2,
        bolusIob: 1.6,
        insulinActivity: 0.01,
        cob: 9,
        tick: '+2',
        bg: 111,
        carbsReq: 4,
        carbsReqWithin: 15,
      ),
    ]);

    final statuses = await db.localMirrorDao.getDeviceStatusesBetween(
      DateTime.fromMillisecondsSinceEpoch(0),
      DateTime.fromMillisecondsSinceEpoch(2000),
    );

    expect(statuses, hasLength(1));

    final aapsStatus = statuses.single;
    expect(aapsStatus.source, domain.DeviceStatusSource.aaps.storageValue);
    expect(aapsStatus.bg, 111);
    expect(aapsStatus.externalId, 'status-1');
    expect(aapsStatus.iob, 1.4);
    expect(aapsStatus.basalIob, -0.2);
    expect(aapsStatus.bolusIob, 1.6);
    expect(aapsStatus.insulinActivity, 0.01);
    expect(aapsStatus.cob, 9);
    expect(aapsStatus.tick, '+2');
    expect(aapsStatus.carbsReq, 4);
    expect(aapsStatus.carbsReqWithin, 15);
  });
}

BolusCalculatorResult _testBolusCalculatorResult({
  double? carbs,
  double? totalInsulin,
}) {
  return BolusCalculatorResult(
    id: null,
    basalIob: null,
    bolusIob: null,
    carbs: carbs,
    carbsInsulin: null,
    cob: null,
    cobInsulin: null,
    dateCreated: null,
    glucoseDifference: null,
    glucoseInsulin: null,
    glucoseTrend: null,
    glucoseValue: null,
    ic: null,
    isf: null,
    note: null,
    otherCorrection: null,
    percentageCorrection: null,
    profileName: null,
    superbolusInsulin: null,
    targetBGHigh: null,
    targetBGLow: null,
    timestamp: null,
    totalInsulin: totalInsulin,
    trendInsulin: null,
    utcOffset: null,
    version: null,
    wasBasalIOBUsed: null,
    wasBolusIOBUsed: null,
    wasCOBUsed: null,
    wasGlucoseUsed: null,
    wasSuperbolusUsed: null,
    wasTempTargetUsed: null,
    wasTrendUsed: null,
    wereCarbsUsed: null,
  );
}
