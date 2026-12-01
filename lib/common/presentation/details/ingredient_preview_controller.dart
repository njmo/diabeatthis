import '../../../features/ingredients/data/models/ingredient_details_data.dart';
import '../../app_mode/application_device_mode.dart';
import '../../ingredient_catalog/ingredient_identity.dart';

enum IngredientOriginLabel { catalog, catalogCopy, local, child, caregiver }

class IngredientPreviewController {
  const IngredientPreviewController(
    this.data, {
    required this.onOpenMeal,
    this.role = ApplicationDeviceMode.patient,
    this.mirrorId,
    this.showUsages = true,
    this.showHistory = true,
    this.showConfidence = true,
    this.showPortions = true,
  });

  final IngredientDetailsData data;
  final ApplicationDeviceMode role;
  final String? mirrorId;

  IngredientOriginLabel? get originLabel {
    final origin = data.origin;
    if (origin?.identity.source == IngredientSource.firebase) {
      return IngredientOriginLabel.catalog;
    }
    if (origin?.creationMethod == 'catalog_copy') {
      return IngredientOriginLabel.catalogCopy;
    }
    final key = mirrorId ?? origin?.mirrorId;
    if (origin == null &&
        key == null &&
        role == ApplicationDeviceMode.patient) {
      return null;
    }
    final createdByCaregiver =
        key != null && key != 'ingredients_${data.ingredient.id}';
    if (role == ApplicationDeviceMode.caregiver) {
      return createdByCaregiver
          ? IngredientOriginLabel.local
          : IngredientOriginLabel.child;
    }
    return createdByCaregiver
        ? IngredientOriginLabel.caregiver
        : IngredientOriginLabel.local;
  }

  final void Function(int id) onOpenMeal;
  final bool showUsages;
  final bool showHistory;
  final bool showConfidence;
  final bool showPortions;

  void openMeal(int id) => onOpenMeal(id);
}
