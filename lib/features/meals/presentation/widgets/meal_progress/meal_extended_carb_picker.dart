import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../../common/l10n/language.dart';
import '../../../../../common/widgets/meal_progress/meal_next_step_panel.dart';
import '../../../../../common/widgets/responsive_bottom_sheet.dart';
import '../../../../../core/domain/model/extended_carb.dart';
import '../../../data/domain/use_cases/link_meal_extended_carb.dart';

class MealExtendedCarbPrompt extends StatelessWidget {
  const MealExtendedCarbPrompt({
    super.key,
    required this.entry,
    required this.onAccept,
  });

  final ExtendedCarb entry;
  final VoidCallback onAccept;

  @override
  Widget build(BuildContext context) {
    final time = DateFormat.MMMd(
      lang.localeName,
    ).add_Hm().format(entry.createdAt);
    final amounts = lang.mealLinkExtendedCarbsEntry(
      entry.carbs,
      Duration(milliseconds: entry.duration).inMinutes,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lang.mealConfirmDetectedExtendedCarbs(amounts, time),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        MealNextStepAction(
          icon: Icons.check_rounded,
          label: lang.mealAcceptDetectedExtendedCarbs,
          onPressed: onAccept,
        ),
      ],
    );
  }
}

Future<ExtendedCarb?> pickMealExtendedCarb(
  BuildContext context,
  MealExtendedCarbChoices choices,
) => showResponsiveBottomSheet<ExtendedCarb>(
  context: context,
  isScrollControlled: true,
  constraints: BoxConstraints(
    maxHeight: MediaQuery.sizeOf(context).height * .75,
  ),
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            lang.mealLinkExtendedCarbsTitle,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (choices.entries.isEmpty)
            Text(lang.mealLinkExtendedCarbsEmpty)
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: choices.entries.length,
                itemBuilder: (_, index) {
                  final entry = choices.entries[index];
                  return ListTile(
                    leading: const Icon(Icons.restaurant_outlined),
                    title: Text(
                      lang.mealLinkExtendedCarbsEntry(
                        entry.carbs,
                        Duration(milliseconds: entry.duration).inMinutes,
                      ),
                    ),
                    subtitle: Text(
                      DateFormat.MMMd(
                        lang.localeName,
                      ).add_Hm().format(entry.createdAt),
                    ),
                    trailing: TextButton(
                      onPressed: () => Navigator.pop(context, entry),
                      child: Text(lang.mealLinkExtendedCarbsConfirm),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    ),
  ),
);
