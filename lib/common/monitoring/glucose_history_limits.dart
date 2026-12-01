import '../../core/domain/model/glucose.dart';

/// A two-hour dashboard at a 30-second cadence, including both boundaries.
const dashboardGlucoseHistoryLimit = 241;

List<Glucose> orderedDashboardGlucose(Iterable<Glucose> readings) {
  final byTimestamp = {
    for (final reading in readings)
      reading.date.millisecondsSinceEpoch: reading,
  };
  final latest = byTimestamp.values.toList()
    ..sort((a, b) => b.date.compareTo(a.date));
  return latest.take(dashboardGlucoseHistoryLimit).toList();
}
