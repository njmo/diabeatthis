import 'package:flutter/material.dart';

import '../../ingredient_catalog/ingredient_catalog_repository.dart';
import '../../ingredient_catalog/ingredient_search_item.dart';
import '../../ingredient_catalog/local_ingredient_search_repository.dart';
import '../../ingredient_catalog/unified_ingredient_search_use_case.dart';
import '../../ingredient_catalog/widgets/ingredient_search_picker.dart';
import '../../routing/form_route_guard.dart';
import '../family_ingredient_search_repository.dart';

Future<IngredientSearchItem?> showFamilyIngredientPicker(
  BuildContext context, {
  required List<Map<String, dynamic>> rows,
  required IngredientCatalogRepository catalog,
  FormRouteGuard? routeGuard,
  VoidCallback? onCreate,
}) => showFamilyIngredientSearchPicker(
  context,
  local: FamilyIngredientSearchRepository(rows),
  catalog: catalog,
  routeGuard: routeGuard,
  onCreate: onCreate,
);

/// [onCreate] runs after the picker closes with no selection, exposing the
/// same "create new ingredient" entry as the child's search.
Future<IngredientSearchItem?> showFamilyIngredientSearchPicker(
  BuildContext context, {
  required LocalIngredientSearchRepository local,
  required IngredientCatalogRepository catalog,
  FormRouteGuard? routeGuard,
  Duration queryDebounce = Duration.zero,
  VoidCallback? onCreate,
}) => showIngredientSearchPicker(
  context,
  queryDebounce: queryDebounce,
  routeGuard: routeGuard,
  onCreate: onCreate,
  useCase: UnifiedIngredientSearchUseCase(local: local, catalog: catalog),
);
