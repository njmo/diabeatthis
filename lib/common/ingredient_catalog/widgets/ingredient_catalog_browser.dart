import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/ingredients/data/models/ingredient_details_data.dart';
import '../../l10n/language.dart';
import '../../presentation/details/ingredient_details_view.dart';
import '../../presentation/details/ingredient_preview_controller.dart';
import '../../routing/form_route_guard.dart';
import '../catalog_ingredient.dart';
import '../ingredient_catalog_providers.dart';
import '../ingredient_search_controller.dart';
import 'ingredient_search_picker.dart';

class IngredientCatalogBrowser extends ConsumerStatefulWidget {
  const IngredientCatalogBrowser({
    super.key,
    required this.openSaved,
    this.routeGuard,
    this.isCurrent,
    this.onCreate,
  });

  final Future<void> Function(int id) openSaved;
  final FormRouteGuard? routeGuard;
  final bool Function()? isCurrent;
  final Future<void> Function(CatalogIngredient? ingredient)? onCreate;

  @override
  ConsumerState<IngredientCatalogBrowser> createState() =>
      _IngredientCatalogBrowserState();
}

class _IngredientCatalogBrowserState
    extends ConsumerState<IngredientCatalogBrowser> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _browse() async {
    final isCurrent = widget.isCurrent;
    final openSaved = widget.openSaved;
    final onCreate = widget.onCreate;
    bool current() => mounted && (isCurrent?.call() ?? true);
    if (!current()) return;
    final useCase = ref.read(unifiedIngredientSearchUseCaseProvider);
    final controller = IngredientSearchController(useCase);
    final guard = widget.routeGuard ?? formRouteGuardOf(context);
    final language = Localizations.localeOf(context).languageCode;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      var createManually = false;
      final item = await showIngredientSearchPicker(
        context,
        routeGuard: guard,
        useCase: useCase,
        onCreate: onCreate == null ? null : () => createManually = true,
      );
      if (!current()) return;
      if (item == null) {
        if (createManually) await onCreate?.call(null);
        return;
      }
      if (item.localIngredientId case final id?) {
        await openSaved(id);
        return;
      }
      final food = await controller.loadProduct(item, languageCode: language);
      if (!mounted || !current()) return;
      final createFromResult = await showDialog<bool>(
        context: context,
        builder: (context) => guard(
          IngredientCatalogPreview(
            onCreate: onCreate == null
                ? null
                : () => Navigator.pop(context, true),
            data: IngredientDetailsData(
              ingredient: Ingredient(
                id: 0,
                name: food.name,
                carbsPer100g: food.carbsPer100g,
                fatPer100g: food.fatPer100g,
                fiberPer100g: food.fiberPer100g,
                proteinPer100g: food.proteinPer100g,
                nutritionConfidence: 0,
                isReference: false,
                carbsLabelMode: food.carbsLabelMode,
                kcalPer100g: food.kcalPer100g,
                iconAssetPath: food.iconAssetPath,
              ),
              portions: [],
              usages: [],
              history: [],
              confidenceIsAssessed: false,
            ),
          ),
        ),
      );
      if (createFromResult == true && current()) await onCreate?.call(food);
    } catch (_) {
      if (current()) setState(() => _failed = true);
    } finally {
      controller.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      OutlinedButton.icon(
        onPressed: _busy ? null : _browse,
        icon: const Icon(Icons.search),
        label: Text(context.lang.addIngredientSearchTitle),
      ),
      if (_failed) Text(context.lang.catalogSelectFailed),
    ],
  );
}

class IngredientCatalogPreview extends StatelessWidget {
  const IngredientCatalogPreview({
    super.key,
    required this.data,
    this.onCreate,
  });

  final IngredientDetailsData data;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: Scaffold(
      appBar: AppBar(
        title: Text(context.lang.ingredientDetailsTitle),
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonLabel,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      bottomNavigationBar: onCreate == null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: onCreate,
                icon: const Icon(Icons.add),
                label: Text(context.lang.addIngredientTitle),
              ),
            ),
      body: IngredientDetailsView(
        controller: IngredientPreviewController(
          data,
          onOpenMeal: (_) {},
          showUsages: false,
          showHistory: false,
          showPortions: false,
        ),
      ),
    ),
  );
}
