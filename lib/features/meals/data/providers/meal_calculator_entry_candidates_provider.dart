import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/data_sources/local_mirror/mappers/bolus_wizard_drift_mapper.dart';
import '../../../../core/domain/model/bolus_wizard.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../domain/use_cases/link_calculator_entry_and_continue.dart';
import '../repositories/meal_wizard_link_repository.dart';

/// How far back the child may look for the calculator entry of a meal.
const mealCalculatorEntryLookback = Duration(hours: 3);

typedef MealCalculatorEntryCandidate = ({
  BolusWizard wizard,
  bool linkedElsewhere,
});

/// Recent AAPS calculator entries, newest first, for linking to [mealId].
/// Entries linked to another meal stay listed but cannot be chosen.
final mealCalculatorEntryCandidatesProvider = FutureProvider.autoDispose
    .family<List<MealCalculatorEntryCandidate>, int>((ref, mealId) async {
      final db = ref.watch(databaseProvider);
      final now = clock.now();
      final rows = await db.localMirrorDao.getBolusWizardsBetween(
        now.subtract(mealCalculatorEntryLookback),
        now,
      );
      final wizards = [
        for (final row in rows.reversed)
          if (row.toDomain() case final wizard
              when mealCalculatorEntryCoversBolus(wizard))
            wizard,
      ];
      final links = (await MealWizardLinkRepository(
        db,
      ).forWizards(wizards)).where((link) => !link.dismissed);
      return [
        for (final wizard in wizards)
          (
            wizard: wizard,
            linkedElsewhere: links.any(
              (link) => link.matches(wizard) && link.mealId != mealId,
            ),
          ),
      ];
    });
