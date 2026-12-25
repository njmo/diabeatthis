import '../../core/domain/model/meal_status_flow.dart';
import 'meal_add_on_bolus_context.dart';

/// The meal's first calculator request as the monitor last recorded it: the
/// grams it asked for and how many of them AAPS already shows.
typedef MealFirstRequestAmounts = ({
  int carbs,
  int extendedCarbs,
  int enteredCarbs,
  int enteredExtendedCarbs,

  /// Whether [enteredCarbs] excludes calculator entries of other meals.
  bool carbsOwnershipKnown,
});

/// The one thing the child is asked to do next for an active meal.
enum MealNextAction {
  /// The first request, before eating: its amounts live in the monitor.
  enterCalculator,
  enterCarbs,
  enterExtendedCarbs,
  enterCarbsAndExtendedCarbs,

  /// AAPS shows a calculator entry the meal could not link to itself.
  confirmCalculatorEntry,
  startEating,
  finishEating,
  confirmAmounts,

  /// The recorded state does not say what is missing: never shown as done.
  check,
  done,
}

/// What an active meal still waits for, projected from the recorded evidence
/// only: the status, the meal's open request and what the monitor has seen.
///
/// The bolus and the eCarbs stay separate requirements; [action] only picks
/// which one to show first. An instruction shown in AAPS is not evidence.
class MealNextStep {
  const MealNextStep(
    this.action, {
    this.carbs,
    this.extendedCarbs,
    this.enteredCarbs,
    this.enteredExtendedCarbs,
    this.bolusPending = false,
    this.extendedCarbsPending = false,
    this.canContinueWithoutLink = false,
    this.canSkipExtendedCarbs = false,
    this.canStartEatingWithoutExtendedCarbs = false,
  });

  final MealNextAction action;

  /// Grams to enter in the calculator, when the open request names them.
  final int? carbs;

  /// eCarbs grams still to enter, when the open request names them.
  final int? extendedCarbs;

  /// Grams of the same request that AAPS already shows, so the card can mark
  /// them done next to the ones still missing.
  final int? enteredCarbs;
  final int? enteredExtendedCarbs;
  final bool bolusPending;
  final bool extendedCarbsPending;

  /// The child may confirm a bolus the meal could not link (the manual
  /// continuation's own rules: no awaited bolus, no unentered eCarbs).
  final bool canContinueWithoutLink;

  /// The remaining eCarbs may be skipped once the ordinary carbs are covered.
  final bool canSkipExtendedCarbs;

  /// The child may start eating without the first request's eCarbs.
  final bool canStartEatingWithoutExtendedCarbs;

  /// Part of the carbs is in the calculator and only the rest is missing.
  bool get carbsPartlyEntered => enteredCarbs != null && carbs != null;

  /// The step waits for an entry in AAPS rather than an action in this app.
  bool get waitsForAaps => switch (action) {
    MealNextAction.enterCalculator ||
    MealNextAction.enterCarbs ||
    MealNextAction.enterExtendedCarbs ||
    MealNextAction.enterCarbsAndExtendedCarbs ||
    MealNextAction.confirmCalculatorEntry => true,
    _ => false,
  };
}

/// [request] is the meal's open add-on or completion request, if any;
/// [waitingForExtraBolus] says an additional serving waits for its bolus;
/// [calculatorEntrySeen] that AAPS has a calculator entry for the meal that
/// is not linked yet; [waitHeldByExtendedCarbs] that the wait before eating
/// is held until the first request's eCarbs appear; [firstRequest] gives the
/// first request's grams, used only while no later request is open.
MealNextStep? mealNextStep({
  required String status,
  MealAddOnBolusContext? request,
  bool waitingForExtraBolus = false,
  bool calculatorEntrySeen = false,
  bool waitHeldByExtendedCarbs = false,
  MealFirstRequestAmounts? firstRequest,
}) {
  if (status == 'waiting-for-bolus' ||
      (status == 'eating-extra' && waitingForExtraBolus)) {
    return _requestStep(
      status: status,
      request: request,
      calculatorEntrySeen: calculatorEntrySeen,
      firstRequest: firstRequest,
    );
  }
  if (status == 'bolused-waiting') {
    if (!waitHeldByExtendedCarbs) {
      return const MealNextStep(MealNextAction.startEating);
    }
    final extendedCarbs = _split(
      firstRequest?.extendedCarbs,
      firstRequest?.enteredExtendedCarbs,
    );
    // The monitor accepted this meal's bolus (the status says so, as does the
    // done bolus step), so its requested carbs count as in AAPS.
    return MealNextStep(
      MealNextAction.enterExtendedCarbs,
      extendedCarbs: extendedCarbs.missing,
      enteredExtendedCarbs: extendedCarbs.entered,
      enteredCarbs: _positive(firstRequest?.carbs),
      extendedCarbsPending: true,
      canStartEatingWithoutExtendedCarbs: true,
    );
  }
  if (mealStatusesStartingEating.contains(status) || status == 'eating-extra') {
    return const MealNextStep(MealNextAction.finishEating);
  }
  if (mealStatusReadyToSummarize(status)) {
    return const MealNextStep(MealNextAction.confirmAmounts);
  }
  return switch (status) {
    'summarized' => const MealNextStep(MealNextAction.done),
    'planned' || 'skipped' || 'interrupted' => null,
    _ => const MealNextStep(MealNextAction.check),
  };
}

int? _positive(int? grams) => grams != null && grams > 0 ? grams : null;

({int? entered, int? missing}) _split(int? requested, int? entered) {
  final total = requested ?? 0;
  final done = (entered ?? 0).clamp(0, total);
  return (entered: _positive(done), missing: _positive(total - done));
}

MealNextStep _requestStep({
  required String status,
  required MealAddOnBolusContext? request,
  required bool calculatorEntrySeen,
  required MealFirstRequestAmounts? firstRequest,
}) {
  final waitingForBolus = status == 'waiting-for-bolus';
  // Only the first request has no saved amounts the seen entry could miss.
  if (request == null) {
    // Calculator carbs of other meals are excluded when the monitor could
    // read the links; a partial entry then shows its part as done and asks
    // only for the rest. Without that read the sum may hold another meal's
    // entry, so seen carbs drop the chip rather than turn green or invite a
    // second entry.
    final carbs = firstRequest?.carbsOwnershipKnown == true
        ? _split(firstRequest?.carbs, firstRequest?.enteredCarbs)
        : (firstRequest?.enteredCarbs ?? 0) > 0
        ? (entered: null, missing: null)
        : (entered: null, missing: _positive(firstRequest?.carbs));
    // eCarbs counts exclude entries owned elsewhere or left unlinked; a
    // partial entry shows its part as done and only the rest as missing.
    final extendedCarbs = _split(
      firstRequest?.extendedCarbs,
      firstRequest?.enteredExtendedCarbs,
    );
    return MealNextStep(
      // An entry seen by counting another meal's carbs does not cover this
      // one: while its own carbs fall short, the calculator stays the step.
      calculatorEntrySeen &&
              !(firstRequest?.carbsOwnershipKnown == true &&
                  carbs.missing != null)
          ? MealNextAction.confirmCalculatorEntry
          : MealNextAction.enterCalculator,
      carbs: carbs.missing,
      enteredCarbs: carbs.entered,
      extendedCarbs: extendedCarbs.missing,
      enteredExtendedCarbs: extendedCarbs.entered,
      bolusPending: true,
      extendedCarbsPending: extendedCarbs.missing != null,
      canContinueWithoutLink: waitingForBolus,
    );
  }
  final carbs = request.awaitingBolus ? request.requestedCarbs : 0;
  final extendedCarbs = request.extendedCarbsConfirmed
      ? 0
      : request.requestedExtendedCarbs;
  final bolusPending = request.awaitingBolus;
  final extendedCarbsPending = extendedCarbs > 0;
  final action = bolusPending && extendedCarbsPending
      ? MealNextAction.enterCarbsAndExtendedCarbs
      // A seen entry cannot stand in for the awaited bolus: the manual
      // continuation refuses it, so the calculator stays the way forward.
      : bolusPending
      ? MealNextAction.enterCarbs
      : extendedCarbsPending
      ? MealNextAction.enterExtendedCarbs
      : calculatorEntrySeen && waitingForBolus
      ? MealNextAction.confirmCalculatorEntry
      : MealNextAction.check;
  return MealNextStep(
    action,
    carbs: bolusPending && carbs > 0 ? carbs : null,
    extendedCarbs: extendedCarbsPending ? extendedCarbs : null,
    enteredExtendedCarbs: request.extendedCarbsConfirmed
        ? _positive(request.requestedExtendedCarbs)
        : null,
    bolusPending: bolusPending,
    extendedCarbsPending: extendedCarbsPending,
    canContinueWithoutLink:
        waitingForBolus && !bolusPending && !extendedCarbsPending,
    canSkipExtendedCarbs: !bolusPending && extendedCarbsPending,
  );
}
