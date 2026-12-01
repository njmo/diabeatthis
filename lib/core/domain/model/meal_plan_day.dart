/// A calendar-day plan has a local date and no time of day.
bool isUpcomingMealPlanDay(String? value, DateTime now) {
  if (value == null) return false;
  final day = DateTime.tryParse(value);
  if (day == null || day.toIso8601String().split('T').first != value) {
    return false;
  }
  final local = now.toLocal();
  final today = DateTime(local.year, local.month, local.day);
  final lastDay = DateTime(local.year, local.month, local.day + 365);
  return !day.isBefore(today) && !day.isAfter(lastDay);
}
