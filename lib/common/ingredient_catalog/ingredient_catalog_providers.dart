import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data_sources/firestore/firestore_provider.dart';
import '../../core/domain/database.dart';
import '../../core/drift/providers/database_provider.dart';
import 'drift_ingredient_origin_repository.dart';
import 'drift_selected_catalog_ingredient_store.dart';
import 'firebase_ingredient_catalog_repository.dart';
import 'ingredient_catalog_repository.dart';
import 'ingredient_origin_repository.dart';
import 'ingredient_search_item.dart';
import 'local_ingredient_search_repository.dart';
import 'select_ingredient_search_item_use_case.dart';
import 'selected_catalog_ingredient_store.dart';
import 'unified_ingredient_search_use_case.dart';

final catalogRepositoryProvider = Provider<IngredientCatalogRepository>((ref) {
  return FirebaseIngredientCatalogRepository.sdk(ref.watch(firestoreProvider));
});
final localIngredientSearchRepositoryProvider =
    Provider<LocalIngredientSearchRepository>(
      (ref) => _ApplicationIngredientSearch(ref.watch(primaryDatabaseProvider)),
      dependencies: [primaryDatabaseProvider],
    );
final selectedCatalogIngredientStoreProvider =
    Provider<SelectedCatalogIngredientStore>(
      (ref) => DriftSelectedCatalogIngredientStore(ref.watch(databaseProvider)),
    );
final unifiedIngredientSearchUseCaseProvider =
    Provider<UnifiedIngredientSearchUseCase>(
      (ref) => UnifiedIngredientSearchUseCase(
        local: ref.watch(localIngredientSearchRepositoryProvider),
        catalog: ref.watch(catalogRepositoryProvider),
      ),
      dependencies: [localIngredientSearchRepositoryProvider],
    );

final selectIngredientSearchItemUseCaseProvider =
    Provider<SelectIngredientSearchItemUseCase>(
      (ref) => SelectIngredientSearchItemUseCase(
        catalog: ref.watch(catalogRepositoryProvider),
        store: ref.watch(selectedCatalogIngredientStoreProvider),
      ),
    );

final ingredientOriginRepositoryProvider = Provider<IngredientOriginRepository>(
  (ref) => DriftIngredientOriginRepository(ref.watch(databaseProvider)),
);

class _ApplicationIngredientSearch implements LocalIngredientSearchRepository {
  const _ApplicationIngredientSearch(this.database);
  final Database database;
  @override
  Future<List<IngredientSearchItem>> search(String query, {int limit = 20}) =>
      database.searchIngredients(query, limit: limit);
}
