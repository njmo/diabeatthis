import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/model/meal.dart';
import '../../../../core/drift/providers/database_provider.dart';
import '../../domain/use_cases/watch_dashboard_meals_use_case.dart';
import 'time_now_provider.dart';

final dashboardMealsProvider = StreamProvider.autoDispose<List<Meal>>((ref) {
  final day = ref.watch(
    timeNowProvider.select((time) {
      final now = (time.asData?.value ?? clock.now()).toLocal();
      return DateTime(now.year, now.month, now.day);
    }),
  );
  return WatchDashboardMealsUseCase(ref.watch(primaryDatabaseProvider))(day);
}, dependencies: [primaryDatabaseProvider]);
