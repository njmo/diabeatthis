import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../common/l10n/language.dart';
import '../../../../common/widgets/search_bar_action_button.dart';
import '../../../../common/widgets/search_text_field.dart';
import '../../data/models/ingredient_filter_item.dart';
import '../../data/models/ingredient_filter_limits.dart';
import '../../data/providers/ingredient_filter_controller.dart';
import 'ingredient_multi_picker_sheet.dart';
import 'selected_ingredient_chips.dart';

class IngredientListFilter extends HookConsumerWidget {
  final String hintText;
  final String initialQuery;
  final ValueChanged<String> onQueryChanged;
  final EdgeInsetsGeometry padding;
  final List<Widget> trailingActions;
  final bool allowIngredientSelection;
  final bool autofocus;

  const IngredientListFilter({
    super.key,
    required this.hintText,
    this.initialQuery = '',
    this.trailingActions = const [],
    this.allowIngredientSelection = true,
    this.autofocus = false,
    required this.onQueryChanged,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 6),
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const filterRowHeight = 48.0;
    final queryController = useTextEditingController(text: initialQuery);
    final selectedIngredients = allowIngredientSelection
        ? ref.watch(ingredientFilterProvider)
        : const <IngredientFilterItem>[];
    final hasRemovableIngredients = selectedIngredients.any(
      (ingredient) => ingredient.removable,
    );
    final canAddIngredient =
        selectedIngredients.length < ingredientFilterSelectionLimit;

    Future<void> addIngredientFilter() async {
      ref
          .read(ingredientFilterDraftProvider.notifier)
          .overrideItems(ref.read(ingredientFilterProvider));

      final selected = await showIngredientMultiPickerSheet(context: context);
      if (selected == null) {
        return;
      }
      ref.read(ingredientFilterProvider.notifier).overrideItems(selected);
    }

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: filterRowHeight,
                  child: SearchTextField(
                    controller: queryController,
                    hintText: hintText,
                    autofocus: autofocus,
                    onChanged: onQueryChanged,
                  ),
                ),
              ),
              if (allowIngredientSelection && canAddIngredient) ...[
                const SizedBox(width: 8),
                IngredientFilterButton(
                  height: filterRowHeight,
                  onPressed: addIngredientFilter,
                ),
              ],
              for (final action in trailingActions) ...[
                const SizedBox(width: 8),
                action,
              ],
            ],
          ),
          if (selectedIngredients.isNotEmpty) ...[
            const SizedBox(height: 5),
            SelectedIngredientChips(
              ingredients: selectedIngredients,
              onRemove: ref
                  .read(ingredientFilterProvider.notifier)
                  .removeIngredient,
              onClearAll: hasRemovableIngredients
                  ? ref
                        .read(ingredientFilterProvider.notifier)
                        .clearAdditionalIngredients
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class IngredientFilterButton extends StatelessWidget {
  final double height;
  final VoidCallback onPressed;

  const IngredientFilterButton({
    super.key,
    required this.height,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SearchBarActionButton(
      size: height,
      tooltip: context.lang.ingredientAddFilterTooltip,
      icon: const Icon(Icons.add_chart_sharp),
      onPressed: onPressed,
    );
  }
}
