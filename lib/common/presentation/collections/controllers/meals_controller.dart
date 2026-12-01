import '../../../../core/domain/model/meal.dart';
import '../../../history/history_day_group.dart';
import '../models/collection_state.dart';
import 'collection_controller.dart';

class MealsController implements CollectionController<Meal> {
  const MealsController({
    required this.state,
    required this.open,
    this.onLoadMore,
    required this.onRetry,
    this.delete,
  });
  @override
  final CollectionState<Meal> state;
  final void Function(Meal)? open;
  final Future<bool> Function(Meal)? delete;
  final void Function()? onLoadMore;
  final void Function() onRetry;
  @override
  void loadMore() => onLoadMore?.call();
  @override
  void retry() => onRetry();
}

extension MealHistoryDays on MealsController {
  List<HistoryDayGroup<Meal>> get days =>
      groupHistoryByDay(state.items, (meal) => meal.scheduleDate);
}
