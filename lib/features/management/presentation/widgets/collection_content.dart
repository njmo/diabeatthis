import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/app_mode/application_permissions.dart';
import '../../../../common/ingredient_catalog/widgets/ingredient_catalog_browser.dart';
import '../../../../common/l10n/language.dart';
import '../../../../common/presentation/collections/views/collection_section.dart';
import '../../../../core/data_sources/config/data_source_config_provider.dart';
import '../../../activity/presentation/widgets/activity_definition_sheet.dart';
import '../../../activity/presentation/widgets/activity_list.dart';
import '../../../activity/presentation/widgets/activity_log_list.dart';
import '../../../ingredients/presentation/widgets/create_ingredient_sheet.dart';
import '../../../ingredients/presentation/widgets/ingredient_list.dart';
import '../../../meals/presentation/widgets/meal_list.dart';

class CollectionContent extends ConsumerWidget {
  const CollectionContent({
    super.key,
    required this.history,
    required this.selectedIndex,
  });

  final bool history;
  final int selectedIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(dataSourceConfigProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text(context.lang.managementSettingsError(error))),
        data: (_) {
          if (history) {
            return selectedIndex == 0
                ? const MealList()
                : const ActivityLogList();
          }
          final permissions = ref.watch(permissionsProvider);
          if (selectedIndex == 0) {
            return CollectionSection(
              action: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (permissions.canCreateIngredient)
                    CollectionCreateAction(
                      label: context.lang.addIngredientTitle,
                      onCreate: () => showCreateIngredientSheet(context, ref),
                    ),
                  IngredientCatalogBrowser(
                    openSaved: (id) async {
                      await context.router.push(
                        routes.IngredientRoute(ingredientId: id),
                      );
                    },
                  ),
                ],
              ),
              child: const IngredientList(),
            );
          }
          return CollectionSection.create(
            label: context.lang.activityCreateTitle,
            permitted: permissions.canCreateActivity,
            onCreate: () => showActivityDefinitionSheet(context),
            child: const ActivityList(),
          );
        },
      );
}
