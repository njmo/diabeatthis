import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/drift/providers/database_provider.dart';
import '../domain/use_cases/link_meal_extended_carb.dart';

final mealExtendedCarbChoicesProvider = StreamProvider.autoDispose
    .family<MealExtendedCarbChoices?, int>((ref, mealId) {
      final db = ref.watch(databaseProvider);
      return db
          .customSelect(
            'SELECT 1',
            readsFrom: {db.extendedCarb, db.mealExtendedCarbLink},
          )
          .watch()
          .asyncMap((_) => readMealExtendedCarbChoices(db, mealId));
    });
