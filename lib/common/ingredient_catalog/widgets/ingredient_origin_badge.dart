import 'package:flutter/material.dart';

import '../../l10n/language.dart';
import '../../presentation/details/ingredient_preview_controller.dart';

class IngredientOriginBadge extends StatelessWidget {
  const IngredientOriginBadge({super.key, required this.origin});

  final IngredientOriginLabel origin;

  @override
  Widget build(BuildContext context) {
    final fromCloud =
        origin == IngredientOriginLabel.catalog ||
        origin == IngredientOriginLabel.catalogCopy;
    final label = switch (origin) {
      IngredientOriginLabel.catalog => context.lang.ingredientOriginCloud,
      IngredientOriginLabel.catalogCopy =>
        context.lang.ingredientOriginCloudCopy,
      IngredientOriginLabel.local => context.lang.ingredientOriginLocal,
      IngredientOriginLabel.child => context.lang.ingredientOriginChild,
      IngredientOriginLabel.caregiver => context.lang.ingredientOriginCaregiver,
    };
    return Row(
      children: [
        Icon(
          fromCloud
              ? Icons.cloud_download_outlined
              : Icons.phone_android_outlined,
          size: 20,
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(label)),
      ],
    );
  }
}
