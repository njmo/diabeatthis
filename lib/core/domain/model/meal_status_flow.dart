const mealStatusesBlockingAnotherMealActivation = {
  'eating',
  'eating-extra',
  'eating-then-bolus',
  'waiting-for-bolus',
  'bolused-waiting',
  'waited-eating',
  'bolused-eating',
};

bool mealStatusBlocksAnotherMealActivation(String? status) {
  return mealStatusesBlockingAnotherMealActivation.contains(status);
}

const mealStatusesReadyToSummarize = {'eaten', 'eaten-extra', 'eaten-bolused'};

bool mealStatusReadyToSummarize(String? status) =>
    mealStatusesReadyToSummarize.contains(status);

const mealStatusesStartingEating = {
  'eating',
  'eating-then-bolus',
  'bolused-eating',
  'waited-eating',
};

/// Terminal meals remain in history, while actionable meals stay on the dashboard.
bool mealStatusAppearsOnDashboard(String? status) =>
    status == 'planned' ||
    mealStatusBlocksAnotherMealActivation(status) ||
    mealStatusReadyToSummarize(status);
