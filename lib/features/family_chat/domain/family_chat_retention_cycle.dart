int? familyChatCycleWidth(Map policy) => switch (policy['retention']) {
  'day' => Duration.millisecondsPerDay,
  'week' => 7 * Duration.millisecondsPerDay,
  'month' => 30 * Duration.millisecondsPerDay,
  _ => null,
};

int? familyChatCycleDeadline(Map policy, int sentAt) {
  final anchor = policy['cycleStartedAt'];
  final width = familyChatCycleWidth(policy);
  if (anchor is! int || width == null) return null;
  final elapsed = sentAt < anchor ? 0 : sentAt - anchor;
  return anchor + (elapsed ~/ width + 1) * width;
}

int familyChatRetiredBefore(Map policy, int now) {
  final retiredBefore = policy['retiredBefore'] as int? ?? 0;
  final anchor = policy['cycleStartedAt'];
  final width = familyChatCycleWidth(policy);
  if (anchor is! int || width == null) return retiredBefore;
  final shortenedBefore = anchor - width;
  final floor = shortenedBefore > retiredBefore
      ? shortenedBefore
      : retiredBefore;
  if (now - anchor < width) return floor;
  final boundary = now - (now - anchor) % width;
  return boundary > floor ? boundary : floor;
}

int? familyChatMessageDeadline(Map policy, int sentAt) {
  final width = familyChatCycleWidth(policy);
  if (width == null) return null;
  final rolling = sentAt + width;
  final cycle = familyChatCycleDeadline(policy, sentAt);
  return cycle != null && cycle < rolling ? cycle : rolling;
}
