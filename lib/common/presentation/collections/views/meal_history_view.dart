import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/model/meal.dart';
import '../../../../features/ingredients/presentation/widgets/ingredient_list_filter.dart';
import '../../../../features/meals/data/models/meal_list_filter.dart';
import '../../../app_mode/application_permissions.dart';
import '../../../l10n/language.dart';
import '../../../meal/meal_category.dart';
import '../../../widgets/meal_category_field.dart';
import '../controllers/meal_history_provider.dart';
import 'meals_view.dart';

class MealHistoryView extends HookConsumerWidget {
  const MealHistoryView({
    super.key,
    required this.open,
    this.filter,
    this.onQueryChanged,
    this.onFilterChanged,
    this.allowIngredientSelection = false,
    this.recordAction,
    this.status,
    this.allowManualLoadMore = false,
    this.statusLabelFor,
    this.retryFor,
    this.header = const [],
    this.delete,
  });

  final ValueChanged<Meal> open;
  final MealListFilter? filter;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<MealHistoryRequest>? onFilterChanged;
  final bool allowIngredientSelection;
  final Widget? recordAction;
  final Widget? status;
  final bool allowManualLoadMore;
  final String? Function(BuildContext, Meal)? statusLabelFor;
  final VoidCallback? Function(Meal)? retryFor;
  final List<Widget> header;
  final Future<bool> Function(Meal)? delete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(permissionsProvider);
    final category = useState<MealCategory?>(null);
    final query = useState('');
    MealHistoryRequest request() => (
      category: category.value?.name,
      filter:
          filter ?? const MealListFilter.recent().copyWithQuery(query.value),
    );
    final history = ref.watch(mealHistoryProvider(request()));

    return SafeArea(
      bottom: false,
      top: false,
      child: Column(
        children: [
          IngredientListFilter(
            hintText: context.lang.mealSearchHint,
            onQueryChanged: (value) {
              onQueryChanged?.call(value);
              if (filter == null) {
                query.value = value.trim();
                onFilterChanged?.call(request());
              }
            },
            allowIngredientSelection: allowIngredientSelection,
            trailingActions: [
              if (permissions.canRecordPastMeal && recordAction != null)
                recordAction!,
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: MealCategoryField(
              value: category.value,
              filter: true,
              onChanged: (value) {
                category.value = value;
                onFilterChanged?.call(request());
              },
            ),
          ),
          if (status case final indicator?) indicator,
          Expanded(
            child: MealListContent.controlled(
              controller: history,
              allowManualLoadMore: allowManualLoadMore,
              statusLabelFor: statusLabelFor,
              retryFor: retryFor,
              header: header,
              open: open,
              delete: delete,
              allowDelete: permissions.canDeleteMeal,
            ),
          ),
        ],
      ),
    );
  }
}
