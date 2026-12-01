import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/model/ingredient.dart';
import '../../../../features/ingredients/data/providers/ingredient_provider.dart';
import '../models/collection_state.dart';
import 'collection_controller.dart';

class IngredientsController implements CollectionController<Ingredient> {
  const IngredientsController({
    required this.state,
    required this.open,
    this.onLoadMore,
    required this.onRetry,
  });
  @override
  final CollectionState<Ingredient> state;
  final void Function(Ingredient)? open;
  final void Function()? onLoadMore;
  final void Function() onRetry;
  @override
  void loadMore() => onLoadMore?.call();
  @override
  void retry() => onRetry();
}

typedef IngredientCatalogRequest = ({String query, int limit});

final ingredientCatalogProvider = Provider.autoDispose
    .family<
      ({CollectionState<Ingredient> state, void Function() retry}),
      IngredientCatalogRequest
    >((ref, request) {
      final query = request.query.trim();
      final sourceProvider = query.isEmpty
          ? ingredientListStreamProvider
          : ingredientsByQueryStreamProvider(query);
      final source = ref.watch(sourceProvider);
      final items = source.value ?? const [];
      return (
        state: CollectionState(
          items: query.isEmpty ? items.take(request.limit).toList() : items,
          loading: source.isLoading,
          failed: source.hasError,
          hasMore: query.isEmpty && items.length > request.limit,
        ),
        retry: () => ref.invalidate(sourceProvider),
      );
    });
