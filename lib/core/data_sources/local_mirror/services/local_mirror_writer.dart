import 'package:clock/clock.dart';

import '../../../../common/history/bolus_wizard_grouping.dart';
import '../../../../common/meal/meal_bolus_delivery.dart';
import '../../../domain/model/bg_check.dart';
import '../../../domain/model/bolus_wizard.dart';
import '../../../domain/model/correction_bolus.dart';
import '../../../domain/model/device_status.dart';
import '../../../domain/model/extended_carb.dart';
import '../../../domain/model/glucose.dart';
import '../../../domain/model/manual_bolus.dart';
import '../../../domain/model/temporary_target.dart';
import '../../../domain/model/treat.dart';
import '../../../domain/model/treatment_base.dart';
import '../../../drift/dao/local_mirror_dao.dart';
import '../../../drift/models/wizard_identity_conflict.dart';
import '../../../logger/logger.dart';
import '../../config/data_source_config.dart';
import '../mappers/bolus_wizard_drift_mapper.dart';
import '../mappers/correction_bolus_drift_mapper.dart';
import '../mappers/device_status_drift_mapper.dart';
import '../mappers/extended_carb_drift_mapper.dart';
import '../mappers/glucose_drift_mapper.dart';
import '../mappers/manual_bolus_drift_mapper.dart';
import '../mappers/temporary_target_drift_mapper.dart';
import 'reconcile_wizard_carbohydrates.dart';

class LocalMirrorWriter with Logging {
  const LocalMirrorWriter(this._dao);

  final LocalMirrorDao _dao;

  Future<void> mirrorGlucose(Iterable<Glucose> readings) async {
    for (final reading in readings) {
      await _dao.upsertGlucoseReading(reading.toCompanion());
    }
  }

  Future<List<Treatment>> mirrorTreatments(
    Iterable<Treatment> treatments,
    TreatmentsSource source, {
    int? observedAt,
  }) => _dao.transaction(() async {
    final version = observedAt ?? clock.now().millisecondsSinceEpoch;
    final batch = treatments.toList();
    final accepted = <Treatment>[];
    final rejectedWizards = <BolusWizard>{};
    final invalidatedDeliveries = <ManualBolus>[];
    final pendingBoluses = <ManualBolus>[];
    for (final treatment in batch) {
      switch (treatment) {
        case BgCheck():
          if (treatment.isValid) {
            await _dao.upsertSpotGlucose(treatment.reading.toCompanion());
          } else {
            await _dao.deleteSpotGlucose(
              treatment.reading.source.storageValue,
              treatment.reading.externalId!,
            );
          }
        case BolusWizard():
          try {
            final record = treatment.toCompanion(source);
            if (treatment.isValid) {
              final saved = await _dao.upsertBolusWizard(record);
              accepted.add(
                saved.toDomain().copyWith(localId: treatment.localId),
              );
            } else {
              await _dao.deleteBolusWizard(record);
              accepted.add(treatment);
            }
          } on WizardIdentityConflict catch (error) {
            rejectedWizards.add(treatment);
            logW('Wizard mirror conflict: ${error.message}');
          }
          continue;
        case TemporaryTarget():
          if (treatment.isValid) {
            await _dao.upsertTemporaryTarget(treatment.toCompanion(source));
          } else {
            await _dao.deleteTemporaryTargetByCreatedAt(treatment.createdAt);
          }
        case CorrectionBolus():
          if (treatment.isValid) {
            await _dao.upsertCorrectionBolus(treatment.toCompanion(source));
          } else {
            await _dao.deleteCorrectionBolusByCreatedAt(treatment.createdAt);
          }
        case ManualBolus():
          pendingBoluses.add(treatment);
        case Treat():
          if (treatment.externalId case final id?) {
            await _dao.invalidateExtendedCarbReplacedByTreat(
              treatment.createdAt,
              id,
              observedAt: version,
            );
          }
          // Decide after calculator and delivery records have been persisted.
          accepted.add(treatment);
          continue;
        case ExtendedCarb():
          if (!await _dao.upsertExtendedCarb(
            treatment.toCompanion(source),
            observedAt: version,
          )) {
            continue;
          }
        default:
          continue;
      }
      accepted.add(treatment);
    }
    for (final bolus in pendingBoluses) {
      if (bolus.isValid) {
        await _dao.upsertManualBolus(bolus.toCompanion(source));
      } else {
        invalidatedDeliveries.addAll([
          bolus,
          for (final stored in await _dao.getManualBolusesBetween(
            bolus.createdAt,
            bolus.createdAt,
          ))
            stored.toDomain(),
        ]);
        await _dao.deleteManualBolusByCreatedAt(bolus.createdAt);
      }
    }
    final invalidatedWizards = <int, BolusWizard>{};
    for (final delivery in invalidatedDeliveries) {
      if (!delivery.insulin.isFinite || delivery.insulin <= 0) continue;
      final calculators = await _dao.getBolusWizardsBetween(
        delivery.createdAt.subtract(mealBolusDeliveryWindow),
        delivery.createdAt,
      );
      // A later calculator takes over the delivery, so only the latest one
      // before it can be the calculator this cancelled bolus belonged to.
      final preceding =
          calculators
              .where(
                (calculator) =>
                    calculator.createdAt <=
                    delivery.createdAt.millisecondsSinceEpoch,
              )
              .toList()
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      final owner = preceding.lastOrNull;
      if (owner == null ||
          !mealBolusDeliveryFollowsWizard(owner.toDomain(), delivery)) {
        continue;
      }
      // A calculator that kept its own delivery did not lose this bolus.
      final ownerAt = DateTime.fromMillisecondsSinceEpoch(owner.createdAt);
      final windowEnd = ownerAt.add(mealBolusDeliveryWindow);
      final remaining = await _dao.getManualBolusesBetween(ownerAt, windowEnd);
      // Later calculators in the window keep their own boluses.
      final nearby = await _dao.getBolusWizardsBetween(ownerAt, windowEnd);
      if (findMealBolusDelivery(owner.toDomain(), [
            for (final calculator in nearby) calculator.toDomain(),
            for (final bolus in remaining) bolus.toDomain(),
          ]) !=
          null) {
        continue;
      }
      final marked = await _dao.markWizardDeliveryUnresolved(
        DateTime.fromMillisecondsSinceEpoch(owner.createdAt),
      );
      if (marked != null) {
        invalidatedWizards[marked.createdAt] = marked.toDomain();
      }
    }
    final rejectedComponents = <Treat>{};
    if (rejectedWizards.isNotEmpty) {
      for (final entry in BolusWizardGrouping(
        batch,
      ).carbohydrateWizards.entries) {
        if (!rejectedWizards.contains(entry.value)) continue;
        final component = entry.key;
        final nearby = await _dao.getBolusWizardsBetween(
          component.createdAt.subtract(
            BolusWizardGrouping.carbSubmissionWindow,
          ),
          component.createdAt.add(BolusWizardGrouping.carbSubmissionWindow),
        );
        // Keep unmatched intakes visible. Reject only evidence that could be
        // reassigned to another persisted calculator after the identity conflict.
        if (nearby.any(
          (wizard) =>
              wizard.carbs != null &&
              wizard.carbs!.isFinite &&
              (wizard.carbs! - component.carbs).abs() <= 0.001,
        )) {
          rejectedComponents.add(component);
        }
      }
    }
    accepted.removeWhere(rejectedComponents.contains);
    final reconciledBatch = batch
        .where(
          (record) =>
              !rejectedWizards.contains(record) &&
              !rejectedComponents.contains(record),
        )
        .toList();
    final changedWizards = {
      ...invalidatedWizards,
      for (final wizard in await ReconcileWizardCarbohydrates(_dao)(
        reconciledBatch,
        source,
      ))
        wizard.createdAt.millisecondsSinceEpoch: wizard,
    };
    final canonical = <Treatment>[];
    final emittedWizardTimes = <int>{};
    for (final treatment in accepted) {
      if (treatment is BolusWizard && treatment.isValid) {
        final time = treatment.createdAt.millisecondsSinceEpoch;
        final reconciled = changedWizards[time];
        emittedWizardTimes.add(time);
        canonical.add(
          reconciled?.copyWith(localId: treatment.localId) ?? treatment,
        );
      } else {
        canonical.add(treatment);
      }
    }
    // A separate carbohydrate frame can complete or revoke an existing
    // calculator submission. Publish its current persisted component as well.
    canonical.addAll(
      changedWizards.entries
          .where((entry) => !emittedWizardTimes.contains(entry.key))
          .map((entry) => entry.value.copyWith(localId: null)),
    );
    return canonical;
  });

  Future<void> mirrorDeviceStatuses(Iterable<DeviceStatus> statuses) async {
    for (final status in statuses) {
      await _dao.upsertDeviceStatus(status.toCompanion());
    }
  }
}
