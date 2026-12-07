import '../../../../../core/domain/model/bolus_wizard.dart' as domain;
import '../../../../../core/drift/database_impl.dart';
import '../../repositories/meal_wizard_link_repository.dart';
import 'continue_meal_without_bolus_link.dart';

enum MealCalculatorEntryLinkResult {
  linked,

  /// The entry or the meal cannot be linked now; nothing was written.
  refused,

  /// Planned eCarbs must reach AAPS first: continuing closes the request that
  /// tracks them.
  extendedCarbsFirst,
}

/// Whether a calculator entry proposed a bolus for the meal. The proposal is
/// not proof of delivery: the child confirms that before linking.
bool mealCalculatorEntryCoversBolus(domain.BolusWizard wizard) =>
    wizard.isValid &&
    wizard.insulin.isFinite &&
    wizard.insulin > 0 &&
    (wizard.localId != null || wizard.nightscoutObjectId != null);

/// The child names the AAPS calculator entry that covered the meal.
///
/// The link and the meal's next status are committed together, under the
/// manual continuation's own rules; an entry already linked to another meal
/// is never taken over. [extendedCarbsPending] is the calculator request's
/// view of planned eCarbs not yet in AAPS.
Future<MealCalculatorEntryLinkResult> linkCalculatorEntryAndContinue(
  DatabaseImpl db,
  int mealId,
  domain.BolusWizard wizard, {
  bool extendedCarbsPending = false,
}) => db.transaction(() async {
  if (!mealCalculatorEntryCoversBolus(wizard)) {
    return MealCalculatorEntryLinkResult.refused;
  }
  final links = MealWizardLinkRepository(db);
  final assigned = await links.forWizards([wizard]);
  if (assigned.any((link) => !link.dismissed && link.mealId != mealId)) {
    return MealCalculatorEntryLinkResult.refused;
  }
  // The manual continuation closes the calculator request, and with it the
  // only record of planned eCarbs still due in AAPS.
  if (extendedCarbsPending) {
    return MealCalculatorEntryLinkResult.extendedCarbsFirst;
  }
  if (!await continueMealWithoutBolusLink(db, mealId)) {
    return MealCalculatorEntryLinkResult.refused;
  }
  await links.link(
    mealId: mealId,
    localWizardId: wizard.localId,
    remoteWizardId: wizard.remoteSource == null
        ? null
        : wizard.nightscoutObjectId,
    remoteSource: wizard.nightscoutObjectId == null
        ? null
        : wizard.remoteSource,
  );
  return MealCalculatorEntryLinkResult.linked;
});
