import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../common/l10n/language.dart';
import '../../../../common/meal/meal_completion_decision_fact.dart';
import '../../../../core/domain/model/bolus_wizard.dart';
import '../../../meals/presentation/helpers/meal_wizard_relation_label.dart';
import '../../domain/models/day_meal_review_entry.dart';

class DayMealReviewTile extends StatelessWidget {
  final DayMealReviewEntry entry;
  final bool busy;
  final bool canLinkMealToCalculatorEntry;
  final ValueChanged<BolusWizard> onLink;
  final ValueChanged<BolusWizard> onCreate;
  final ValueChanged<int> onUnlink;

  const DayMealReviewTile({
    super.key,
    required this.entry,
    required this.busy,
    required this.canLinkMealToCalculatorEntry,
    required this.onLink,
    required this.onCreate,
    required this.onUnlink,
  });

  @override
  Widget build(BuildContext context) {
    final meal = entry.meal;
    final linked = meal != null && entry.wizards.isNotEmpty;
    final unassigned = meal == null;
    final colors = Theme.of(context).colorScheme;
    final time = DateFormat('HH:mm').format(entry.occurredAt);
    final wizard = unassigned ? entry.wizards.single : null;
    final canLink =
        wizard != null &&
        (wizard.localId != null ||
            (wizard.nightscoutObjectId != null && wizard.remoteSource != null));
    final subtitle = wizard == null
        ? '$time · wpisy kalkulatora: ${entry.wizards.length}'
        : '$time · ${wizard.calculatorResult?.carbs?.toStringAsFixed(0) ?? '—'} g WW';
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(
          linked
              ? Icons.check_circle
              : unassigned
              ? Icons.error
              : Icons.restaurant,
          color: linked
              ? Colors.green.shade700
              : unassigned
              ? Colors.amber.shade800
              : colors.onSurfaceVariant,
          semanticLabel: linked
              ? context.lang.uiLinkedToAMeal
              : unassigned
              ? context.lang.mealToReview
              : context.lang.uiMealRecorded,
        ),
        title: Text(
          meal?.name ?? context.lang.uiCalculatorEntryToReview,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(subtitle),
        ),
        trailing: unassigned && canLinkMealToCalculatorEntry
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton.filledTonal(
                    tooltip: canLink
                        ? context.lang.uiLinkToAMeal
                        : context.lang.mealMissingEntryId,
                    onPressed: busy || !canLink ? null : () => onLink(wizard),
                    icon: const Icon(Icons.link),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: context.lang.uiAddAPastMeal,
                    onPressed: busy || !canLink ? null : () => onCreate(wizard),
                    icon: const Icon(Icons.add),
                  ),
                ],
              )
            : null,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (meal?.completionDecision != null)
            MealCompletionDecisionFact(decision: meal!.completionDecision!),
          if (entry.wizards.isEmpty)
            Text(context.lang.uiMealRecordedNoLinkedCalculatorEntryInThisDay),
          ...entry.wizards.map((wizard) {
            final assignment = entry.assignments
                .where((a) => a.matches(wizard))
                .firstOrNull;
            final carbs = wizard.calculatorResult?.carbs;
            final insulin = wizard.calculatorResult?.totalInsulin;
            return ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                '${DateFormat('HH:mm').format(wizard.createdAt)} · ${carbs?.toStringAsFixed(0) ?? '—'} g WW',
              ),
              subtitle: Text(
                '${assignment?.type.label ?? 'Bez przypisania'} · kalkulator: ${insulin?.toStringAsFixed(2) ?? '—'} j.',
              ),
              trailing: assignment == null || !canLinkMealToCalculatorEntry
                  ? null
                  : IconButton(
                      tooltip: context.lang.uiRemoveLink,
                      onPressed: busy ? null : () => onUnlink(assignment.id),
                      icon: const Icon(Icons.link_off),
                    ),
            );
          }),
          if (unassigned) ...[
            Text(context.lang.uiThisEntryAloneDoesNotConfirmAMealOccurred),
            if (canLinkMealToCalculatorEntry && !canLink)
              Text(
                context.lang.uiTheEntryHasNoIdentifierLinkingWillBeAvailable,
              ),
          ],
        ],
      ),
    );
  }
}
