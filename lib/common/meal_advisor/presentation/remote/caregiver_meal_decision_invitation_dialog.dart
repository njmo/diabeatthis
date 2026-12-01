import 'package:flutter/material.dart';

import '../../../l10n/language.dart';
import '../../../widgets/icon_choice_pair.dart';
import '../../../widgets/meal_start/meal_start_sheet.dart';

class CaregiverMealDecisionInvitationDialog extends StatelessWidget {
  const CaregiverMealDecisionInvitationDialog({
    super.key,
    required this.name,
    this.mealName,
    this.canDecline = true,
    required this.busy,
    required this.failed,
    required this.onAccept,
    required this.onCancel,
    required this.onClose,
  });

  final String name;
  final String? mealName;
  final bool canDecline;
  final bool busy;
  final bool failed;
  final VoidCallback onAccept;
  final VoidCallback onCancel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: MealStartSheet(
      title: context.lang.mealDecisionInvitation(name),
      subtitle: mealName?.trim() ?? '',
      onClose: onClose,
      maxHeightFactor: .75,
      body: IconChoicePair(
        firstIcon: Icons.check_rounded,
        firstLabel: context.lang.mealDecisionInvitationAccept,
        onFirst: busy ? null : onAccept,
        secondIcon: Icons.close_rounded,
        secondLabel: canDecline
            ? context.lang.mealDecisionNotificationDecline
            : MaterialLocalizations.of(context).closeButtonLabel,
        onSecond: busy ? null : (canDecline ? onCancel : onClose),
      ),
      actions: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (failed)
            Text(
              context.lang.mealDecisionRemoteFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
  );
}
