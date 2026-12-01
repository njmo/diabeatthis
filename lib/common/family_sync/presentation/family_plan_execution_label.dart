import 'package:flutter/widgets.dart';

import '../../l10n/language.dart';

String familyPlanExecutionLabel(BuildContext context, String status) =>
    switch (status) {
      'planned' => context.lang.familyPlanScheduled,
      'eating' => context.lang.mealStatusEating,
      'eating-extra' => context.lang.mealStatusEatingExtra,
      'eating-then-bolus' => context.lang.mealStatusEatingThenBolus,
      'bolused-waiting' => context.lang.mealStatusBolusedWaiting,
      'bolused-eating' => context.lang.mealStatusBolusedEating,
      'waited-eating' => context.lang.mealStatusWaitedEating,
      'waiting-for-bolus' => context.lang.mealStatusWaitingForBolus,
      'eaten' || 'eaten-extra' || 'eaten-bolused' => context.lang.mealStatusAte,
      'pending' => context.lang.familyPlanAwaitingConfirmation,
      'recorded' => context.lang.familyPlanCompleted,
      'skipped' || 'missed' || 'deleted' => context.lang.familyPlanSkipped,
      'summarized' => context.lang.familyPlanCompleted,
      'interrupted' => context.lang.familyPlanSkipped,
      _ => context.lang.familyPlanInProgress,
    };
