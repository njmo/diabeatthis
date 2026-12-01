import '../../../features/meals/presentation/models/meal_page_state.dart';

class MealPreviewController {
  const MealPreviewController(
    this.state, {
    this.canUseLocalActions = false,
    this.showAnalysis = false,
    this.onOpenIngredient,
  });

  final MealPageState state;
  final bool canUseLocalActions;
  final bool showAnalysis;
  final void Function(int id)? onOpenIngredient;
}
