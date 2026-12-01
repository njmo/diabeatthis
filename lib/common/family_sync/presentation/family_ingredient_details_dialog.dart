import 'package:flutter/material.dart';

import '../../ingredient_catalog/widgets/ingredient_catalog_browser.dart';
import 'models/family_ingredient_details.dart';

/// Read-only preview of a child-owned record when there is no family scope.
class FamilyIngredientDetailsDialog extends StatelessWidget {
  const FamilyIngredientDetailsDialog({super.key, required this.data});

  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) =>
      IngredientCatalogPreview(data: FamilyIngredientDetails.fromPayload(data));
}
