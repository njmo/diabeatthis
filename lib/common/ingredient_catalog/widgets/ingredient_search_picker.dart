import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../features/ingredients/data/models/ingredient_photo_scan_input.dart';
import '../../../features/ingredients/domain/use_cases/scan_ingredient_from_barcode_use_case.dart';
import '../../../features/ingredients/presentation/controllers/ingredient_photo_search_controller.dart';
import '../../../features/ingredients/presentation/services/ingredient_barcode_scanner.dart';
import '../../../features/ingredients/presentation/services/ingredient_photo_camera.dart';
import '../../../features/ingredients/presentation/widgets/ingredient_search.dart';
import '../../l10n/language.dart';
import '../../routing/form_route_guard.dart';
import '../../widgets/bottom_sheet_step_header.dart';
import '../../widgets/keyboard_aware_bottom_sheet.dart';
import '../../widgets/responsive_bottom_sheet.dart';
import '../ingredient_catalog_providers.dart';
import '../ingredient_search_item.dart';
import '../unified_ingredient_search_use_case.dart';
import 'ingredient_catalog_results.dart';

Future<IngredientSearchItem?> showIngredientSearchPicker(
  BuildContext context, {
  required UnifiedIngredientSearchUseCase useCase,
  FormRouteGuard? routeGuard,
  Duration queryDebounce = Duration.zero,
  VoidCallback? onCreate,
  bool includeReferenceIngredients = true,
  bool searchOnly = false,
  String initialQuery = '',
  IngredientSearchItem? selectedItem,
  Future<void> Function(BuildContext)? onScanBarcode,
}) {
  final guard = routeGuard ?? formRouteGuardOf(context);
  return showResponsiveBottomSheet<IngredientSearchItem>(
    context: context,
    isScrollControlled: true,
    builder: (_) => guard(
      ProviderScope(
        overrides: [
          unifiedIngredientSearchUseCaseProvider.overrideWithValue(useCase),
        ],
        child: IngredientSearchPicker(
          queryDebounce: queryDebounce,
          onCreate: onCreate,
          includeReferenceIngredients: includeReferenceIngredients,
          searchOnly: searchOnly,
          initialQuery: initialQuery,
          selectedItem: selectedItem,
          onScanBarcode: onScanBarcode,
        ),
      ),
    ),
  );
}

class IngredientSearchPicker extends ConsumerStatefulWidget {
  const IngredientSearchPicker({
    super.key,
    this.queryDebounce = Duration.zero,
    this.onCreate,
    this.includeReferenceIngredients = true,
    this.searchOnly = false,
    this.initialQuery = '',
    this.selectedItem,
    this.onScanBarcode,
  });

  final Duration queryDebounce;
  final VoidCallback? onCreate;
  final bool includeReferenceIngredients;
  final bool searchOnly;
  final String initialQuery;
  final IngredientSearchItem? selectedItem;
  final Future<void> Function(BuildContext)? onScanBarcode;

  @override
  ConsumerState<IngredientSearchPicker> createState() =>
      _IngredientSearchPickerState();
}

class _IngredientSearchPickerState
    extends ConsumerState<IngredientSearchPicker> {
  late final TextEditingController _field;
  Timer? _debounce;
  late String _query;
  IngredientSearchItem? _selected;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _field = TextEditingController(text: _query);
    _selected = widget.selectedItem;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  void _search(String text, {bool immediate = false}) {
    _debounce?.cancel();
    setState(() => _selected = null);
    if (immediate ||
        widget.queryDebounce == Duration.zero ||
        text.trim().isEmpty) {
      setState(() => _query = text);
    } else {
      _debounce = Timer(widget.queryDebounce, () {
        if (mounted) setState(() => _query = text);
      });
    }
  }

  void _searchForName(String name) {
    _field.text = name;
    _search(name, immediate: true);
  }

  Future<void> _scanBarcode() async {
    if (_scanning) return;
    FocusScope.of(context).unfocus();
    setState(() => _scanning = true);
    try {
      if (widget.onScanBarcode case final scan?) {
        await scan(context);
        return;
      }
      final code = await ref
          .read(ingredientBarcodeScannerProvider)
          .scan(context);
      if (code == null || !mounted) return;
      final result = await ref
          .read(scanIngredientFromBarcodeUseCaseProvider)
          .call(code);
      if (!mounted) return;
      _searchForName(
        result.name?.trim().isNotEmpty == true ? result.name! : code,
      );
    } catch (_) {
      if (mounted) _showSearchFailure();
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _searchPhoto() async {
    FocusScope.of(context).unfocus();
    final controller = ref.read(
      ingredientPhotoSearchControllerProvider.notifier,
    );
    await controller.captureAndSearch(
      capturePhoto: () =>
          captureIngredientPhoto(context, IngredientPhotoScanPhoto.front),
    );
    if (!mounted) return;
    final state = ref.read(ingredientPhotoSearchControllerProvider);
    final photo = state.asData?.value;
    final name =
        photo?.result?.names
            .where((name) => name.trim().isNotEmpty)
            .firstOrNull ??
        photo?.result?.brand;
    if (name != null && name.trim().isNotEmpty) {
      _searchForName(name);
    } else if (state.hasError ||
        photo?.captureError != null ||
        photo?.result != null) {
      _showSearchFailure();
    }
  }

  void _showSearchFailure() {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(context.lang.catalogSelectFailed)));
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final photo = ref.watch(ingredientPhotoSearchControllerProvider);
    final selected = _selected;
    return KeyboardAwareBottomSheet(
      header: BottomSheetStepHeader(
        title: lang.addIngredientSearchTitle,
        onBack: () => Navigator.of(context).pop(),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IngredientSearchActions(
            isBarcodeScanLoading: _scanning,
            isPhotoSearchLoading: photo.isLoading,
            onScanBarcode: photo.isLoading ? null : _scanBarcode,
            onSearchPhoto: _searchPhoto,
          ),
          const SizedBox(height: 8),
          TextField(
            autofocus: true,
            controller: _field,
            maxLength: 120,
            onChanged: _search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              labelText: lang.ingredientSearchLabel,
              counterText: '',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          if (!widget.searchOnly ||
              _query.trim().isNotEmpty ||
              selected != null)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height * .32).clamp(
                  140.0,
                  280.0,
                ),
              ),
              child: IngredientCatalogResults(
                shrinkWrap: true,
                includeReferenceIngredients: widget.includeReferenceIngredients,
                query: _query,
                selectedLocalId: selected?.localIngredientId,
                selectedItem: selected,
                onSelected: (item) async => setState(() => _selected = item),
              ),
            ),
        ],
      ),
      actions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onCreate case final create?) ...[
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                create();
              },
              icon: const Icon(Icons.add),
              label: Text(lang.ingredientCreateNew),
            ),
            const SizedBox(height: 8),
          ],
          FilledButton(
            onPressed: selected == null
                ? null
                : () => Navigator.of(context).pop(selected),
            child: Text(
              selected == null
                  ? lang.ingredientSelect
                  : lang.ingredientSelectNamed(selected.name),
            ),
          ),
        ],
      ),
    );
  }
}
