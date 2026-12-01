import 'package:clock/clock.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../common/monitoring/glucose_history_limits.dart';
import '../../../../core/domain/model/glucose.dart';

part 'blood_sugar_readings_list_provider.g.dart';

@Riverpod(keepAlive: true)
class BloodSugarReadingsListNotifier extends _$BloodSugarReadingsListNotifier {
  final List<Glucose> _readings = [];

  @override
  AsyncValue<List<Glucose>> build() {
    return const AsyncData([]);
  }

  void update(Glucose glucose) {
    if (_readings.isEmpty) return;

    replaceAll([..._readings, glucose]);
  }

  void replaceAll(Iterable<Glucose> readings) {
    final ordered = orderedDashboardGlucose(readings);
    _readings
      ..clear()
      ..addAll(ordered);

    state = AsyncData(List.unmodifiable(_readings));
  }

  bool syncNeeded() {
    final last = _readings.firstOrNull;
    return _readings.length < 10 ||
        last == null ||
        last.date.isBefore(clock.now().subtract(const Duration(minutes: 5)));
  }
}
