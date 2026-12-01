String familyMealHistorySortKey(String id, Map payload) {
  final day = payload['planned_day'];
  final utc = day is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)
      ? DateTime.tryParse('${day}T00:00:00Z')
      : null;
  final plannedDay =
      utc != null && utc.toIso8601String().startsWith(day as String)
      ? utc.millisecondsSinceEpoch
      : null;
  final time =
      [
        payload['planned_at'],
        plannedDay,
        payload['created_at'],
      ].whereType<int>().firstOrNull ??
      0;
  final shifted = (BigInt.from(time) + BigInt.from(9007199254740991))
      .toString()
      .padLeft(17, '0');
  return '$shifted:${id.padLeft(16, '0')}';
}
