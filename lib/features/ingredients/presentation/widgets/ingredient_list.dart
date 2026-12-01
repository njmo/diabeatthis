import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/presentation/collections/controllers/ingredients_controller.dart';
import '../../data/providers/ingredient_provider.dart'
    show ingredientListPageSize;
import 'ingredient_list/ingredient_list_content.dart';

class IngredientList extends HookConsumerWidget {
  const IngredientList({super.key, this.readCatalog});
  final IngredientsController Function(String query)? readCatalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queryController = useTextEditingController();
    final query = useState('');
    final limit = useState(ingredientListPageSize);
    final remote = readCatalog?.call(query.value);
    final local = remote == null
        ? ref.watch(
            ingredientCatalogProvider((query: query.value, limit: limit.value)),
          )
        : null;
    return SafeArea(
      bottom: false,
      child: IngredientListContent.controlled(
        queryController: queryController,
        onQueryChanged: (value) => query.value = value,
        controller:
            remote ??
            IngredientsController(
              state: local!.state,
              open: (item) => context.router.push(
                routes.IngredientRoute(ingredientId: item.id),
              ),
              onLoadMore: () {
                if (local.state.hasMore) limit.value += ingredientListPageSize;
              },
              onRetry: local.retry,
            ),
      ),
    );
  }
}
