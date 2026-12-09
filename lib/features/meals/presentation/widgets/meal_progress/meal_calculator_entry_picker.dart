import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../../common/l10n/language.dart';
import '../../../../../common/widgets/responsive_bottom_sheet.dart';
import '../../../../../core/domain/model/bolus_wizard.dart';
import '../../../data/providers/meal_calculator_entry_candidates_provider.dart';

/// The child's answer: an AAPS entry whose bolus was delivered, or none
/// ([wizard] null) to continue without a link.
typedef MealCalculatorEntryChoice = ({BolusWizard? wizard});

Future<MealCalculatorEntryChoice?> pickMealCalculatorEntry(
  BuildContext context,
  int mealId,
) => showResponsiveBottomSheet<MealCalculatorEntryChoice>(
  context: context,
  isScrollControlled: true,
  constraints: BoxConstraints(
    maxHeight: MediaQuery.sizeOf(context).height * .75,
  ),
  builder: (_) => MealCalculatorEntryPicker(mealId: mealId),
);

class MealCalculatorEntryPicker extends ConsumerWidget {
  const MealCalculatorEntryPicker({super.key, required this.mealId});

  final int mealId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final candidates = ref.watch(mealCalculatorEntryCandidatesProvider(mealId));
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;

    Widget message(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: muted),
      ),
    );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              lang.mealLinkCalculatorEntryTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              lang.mealLinkCalculatorEntryHint,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: switch (candidates) {
                AsyncData(:final value) when value.isEmpty => message(
                  lang.mealLinkCalculatorEntryEmpty,
                ),
                AsyncData(:final value) => ListView.separated(
                  shrinkWrap: true,
                  itemCount: value.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) =>
                      _EntryTile(candidate: value[index]),
                ),
                AsyncError() => message(lang.mealLinkCalculatorEntryLoadFailed),
                _ => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              },
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop<MealCalculatorEntryChoice>(
                context,
                (wizard: null),
              ),
              child: Text(lang.mealLinkCalculatorEntryWithout),
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({required this.candidate});

  final MealCalculatorEntryCandidate candidate;

  /// The entry only proposed the bolus; the child vouches for delivery.
  Future<void> _choose(
    BuildContext context,
    String amounts,
    String time,
  ) async {
    final delivered = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        constraints: const BoxConstraints(maxWidth: 360),
        title: Text(lang.mealLinkCalculatorEntryConfirmTitle),
        content: Text(lang.mealLinkCalculatorEntryConfirmBody(amounts, time)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(lang.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(lang.mealLinkCalculatorEntryConfirm),
          ),
        ],
      ),
    );
    if (delivered == true && context.mounted) {
      Navigator.pop<MealCalculatorEntryChoice>(context, (
        wizard: candidate.wizard,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final wizard = candidate.wizard;
    final locale = lang.localeName;
    final number = NumberFormat.decimalPattern(locale)
      ..maximumFractionDigits = 2;
    final enabled = !candidate.linkedElsewhere;
    // Carbs and time only: the app never shows insulin as a dose to give.
    final amounts = lang.mealLinkCalculatorEntryAmounts(
      number.format(wizard.carbs),
    );
    final time = DateFormat.Hm(locale).format(wizard.createdAt);
    return Opacity(
      opacity: enabled ? 1 : .5,
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: .5),
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          enabled: enabled,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          leading: CircleAvatar(
            radius: 18,
            backgroundColor: theme.colorScheme.primary.withValues(alpha: .12),
            child: Icon(
              Icons.calculate_outlined,
              size: 18,
              color: theme.colorScheme.primary,
            ),
          ),
          title: Text(
            amounts,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: candidate.linkedElsewhere
              ? Text(lang.mealLinkCalculatorEntryLinkedElsewhere)
              : null,
          trailing: Text(time, style: theme.textTheme.titleSmall),
          onTap: () => _choose(context, amounts, time),
        ),
      ),
    );
  }
}
