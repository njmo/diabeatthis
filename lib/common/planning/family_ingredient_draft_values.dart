import 'dart:convert';

import '../../core/domain/model/carbs_label_mode.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../../features/ingredients/data/drafts/ingredient_draft_validation.dart';
import '../../features/ingredients/data/icons/food_icon_assets.dart';

/// Wire keys of a caregiver ingredient draft. The child allocates the
/// canonical ingredient; the caregiver never writes it locally.
const familyIngredientDraftKeys = [
  'name',
  'brand',
  'barcode',
  'isReference',
  'carbsLabelMode',
  'carbsPer100g',
  'fatPer100g',
  'proteinPer100g',
  'fiberPer100g',
  'nutritionConfidence',
  'iconAssetPath',
];

/// Validates and serializes a new ingredient for a family proposal.
///
/// Device-local icon files are dropped because they cannot exist on the
/// child's phone; only bundled food icon assets travel.
Map<String, dynamic> familyIngredientDraftValues(IngredientDraft draft) {
  if (draft.getIngredientIdOrNull() != null) {
    throw ArgumentError('An existing ingredient is not a new draft');
  }
  final name = draft.name.trim();
  final brand = draft.brand?.trim();
  final barcode = draft.normalizedBarcode;
  final fiber = draft.isReference ? 0.0 : draft.fiberPer100g;
  final normalized = draft.copyWith(fiberPer100g: fiber);
  normalized.validateMacroRanges();
  normalized.validateBarcode();
  if (name.length < 2 ||
      name.length > 120 ||
      (brand != null &&
          brand.isNotEmpty &&
          (brand.length < 2 || brand.length > 30)) ||
      (barcode != null && draft.isReference) ||
      !draft.nutritionConfidence.isFinite ||
      draft.nutritionConfidence < 0 ||
      draft.nutritionConfidence > 1) {
    throw ArgumentError('Invalid ingredient draft');
  }
  final icon = draft.iconAssetPath;
  return {
    'name': name,
    'brand': brand == null || brand.isEmpty ? null : brand,
    'barcode': barcode,
    'isReference': draft.isReference,
    'carbsLabelMode': draft.carbsLabelMode.storageValue,
    'carbsPer100g': draft.carbsPer100g,
    'fatPer100g': draft.fatPer100g,
    'proteinPer100g': draft.proteinPer100g,
    'fiberPer100g': fiber,
    'nutritionConfidence': draft.nutritionConfidence,
    'iconAssetPath': FoodIconAssets.contains(icon) ? icon : null,
  };
}

/// Restores a draft from a rejected proposal so a retry keeps its values.
IngredientDraft familyIngredientDraftFromValues(Map values) =>
    IngredientDraft.draft(
      name: values['name'] as String,
      brand: values['brand'] as String?,
      barcode: values['barcode'] as String?,
      isReference: values['isReference'] == true,
      carbsLabelMode: CarbsLabelModeX.fromStorage(
        values['carbsLabelMode'] as String?,
      ),
      carbsPer100g: (values['carbsPer100g'] as num).toDouble(),
      fatPer100g: (values['fatPer100g'] as num).toDouble(),
      proteinPer100g: (values['proteinPer100g'] as num).toDouble(),
      fiberPer100g: (values['fiberPer100g'] as num).toDouble(),
      nutritionConfidence: (values['nutritionConfidence'] as num).toDouble(),
      iconAssetPath: values['iconAssetPath'] as String?,
    );

/// Identical inline drafts in one meal would create two equal child
/// ingredients; drafts that only share a name remain distinct.
String familyIngredientDraftIdentity(Map values) => 'draft:${jsonEncode({
  for (final key in familyIngredientDraftKeys) key: values[key],
})}';
