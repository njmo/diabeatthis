import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/database.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../../features/ingredients/application/create_ingredient_use_case.dart';
import '../../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../../../features/ingredients/presentation/widgets/create_ingredient_sheet.dart';
import '../../app_mode/application_device_mode.dart';
import '../../ingredient_catalog/ingredient_catalog_providers.dart';
import '../../ingredient_catalog/widgets/ingredient_catalog_browser.dart';
import '../../l10n/language.dart';
import '../../planning/family_ingredient_draft_values.dart';
import '../../presentation/collections/views/collection_section.dart';
import '../../presentation/widgets/ingredient_list_item.dart';
import '../family_access_scope.dart';
import '../family_ingredient_search_repository.dart';
import '../family_plan_record_kind.dart';
import '../family_planning_controller.dart';
import 'family_ingredient_details_dialog.dart';
import 'family_record_page.dart';
import 'family_scope_guard.dart';
import 'models/family_ingredient_view.dart';

/// A pending or rejected ingredient proposal, retried with its saved values.
class FamilyIngredientPlanCard extends StatelessWidget {
  const FamilyIngredientPlanCard({
    super.key,
    required this.plan,
    required this.onRetry,
  });
  final Map<String, dynamic> plan;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    final ingredient = (plan['values'] as Map)['ingredient'] as Map?;
    final rejected = plan['status'] == 'rejected';
    return Card(
      child: ListTile(
        leading: const Icon(Icons.restaurant),
        title: Text(
          ingredient?['name'] as String? ?? context.lang.ingredientCreateNew,
        ),
        subtitle: Text(
          rejected
              ? context.lang.familyPlanRejected
              : context.lang.familyWaitingForAcceptance,
        ),
        trailing: rejected
            ? IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: context.lang.familyPlanRetry,
                onPressed: onRetry,
              )
            : null,
      ),
    );
  }
}

/// Catalog browsing never writes patient data on the caregiver; creation
/// only submits a family proposal.
class FamilyIngredientCatalogSection extends ConsumerStatefulWidget {
  const FamilyIngredientCatalogSection({
    super.key,
    required this.rows,
    this.searchOnly = false,
    this.family,
    this.enabled = true,
  });
  final bool searchOnly;
  final bool enabled;
  final FamilyPlanningController? family;
  final List<Map<String, dynamic>> rows;
  @override
  ConsumerState<FamilyIngredientCatalogSection> createState() =>
      FamilyIngredientCatalogSectionState();
}

class FamilyIngredientCatalogSectionState
    extends ConsumerState<FamilyIngredientCatalogSection> {
  Future<void> preview(
    Map<String, dynamic> data, {
    FamilyAccessScope? scope,
  }) async {
    if (scope != null) {
      if (!scope.isCurrent || !scope.family.complete) return;
      if (data['id'] != null) {
        await FamilyRecordPage.open(
          context,
          scope.family,
          'ingredients',
          data['id'] as int,
        );
        return;
      }
    }
    await showDialog<void>(
      context: context,
      builder: (_) {
        final view = FamilyIngredientDetailsDialog(data: data);
        return scope == null
            ? view
            : FamilyScopeGuard(scope: scope, child: view);
      },
    );
  }

  /// Proposes a new ingredient; the child allocates it after accepting.
  Future<void> create(
    CreateIngredientUseCase creator, {
    IngredientDraft? initial,
  }) async {
    final family = widget.family;
    if (family == null) return;
    final scope = FamilyAccessScope(family);
    if (!scope.isCurrent || !family.complete) return;
    final saved = await showIngredientDraftSheet(
      context,
      initial: initial,
      sharedWithChild: true,
      routeGuard: (child) => FamilyScopeGuard(scope: scope, child: child),
      onSave: (draft) async {
        scope.requireCurrent();
        await creator(draft);
      },
    );
    if (saved != null && mounted && scope.isCurrent) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.lang.ingredientSaved)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final family = widget.family;
    final scope = family == null ? null : FamilyAccessScope(family);
    if (scope != null &&
        scope.isCurrent &&
        ref.watch(applicationDeviceModeProvider).asData?.value ==
            ApplicationDeviceMode.caregiver) {
      final selection = ref.watch(appDatabaseScopeProvider);
      if (selection.role == ApplicationDeviceMode.caregiver &&
          selection.uid == scope.uid &&
          selection.child == scope.owner &&
          selection.source == scope.source) {
        final database = ref.watch(primaryDatabaseProvider);
        final creator = switch (database) {
          IngredientCreationAvailability(canCreateIngredient: true) =>
            ref.watch(createIngredientUseCaseProvider),
          _ => null,
        };
        return _catalog(scope, creator);
      }
    }
    return ProviderScope(
      overrides: [
        localIngredientSearchRepositoryProvider.overrideWithValue(
          FamilyIngredientSearchRepository(List.of(widget.rows)),
        ),
      ],
      child: _catalog(scope, null),
    );
  }

  Widget _catalog(FamilyAccessScope? scope, CreateIngredientUseCase? creator) {
    final family = widget.family;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (creator != null) ...[
          CollectionCreateAction(
            label: context.lang.addIngredientTitle,
            onCreate: !widget.enabled ? null : () => create(creator),
          ),
          const SizedBox(height: 8),
        ],
        IngredientCatalogBrowser(
          onCreate: creator == null || !widget.enabled
              ? null
              : (food) => create(
                  creator,
                  initial: food == null
                      ? null
                      : IngredientDraft.draft(
                          name: food.name,
                          carbsPer100g: food.carbsPer100g,
                          fatPer100g: food.fatPer100g,
                          fiberPer100g: food.fiberPer100g,
                          proteinPer100g: food.proteinPer100g,
                          nutritionConfidence: .25,
                          isReference: false,
                          carbsLabelMode: food.carbsLabelMode,
                          kcalPer100g: food.kcalPer100g,
                          iconAssetPath: food.iconAssetPath,
                        ),
                ),
          isCurrent: scope == null
              ? null
              : () => scope.isCurrent && scope.family.complete,
          routeGuard: scope == null
              ? null
              : (child) => FamilyScopeGuard(scope: scope, child: child),
          openSaved: (id) async {
            final row = widget.rows
                .where(
                  (row) =>
                      row['kind'] == 'ingredients' &&
                      row['id'] == '$id' &&
                      row['deleted'] != true,
                )
                .firstOrNull;
            if (row != null) {
              await preview(
                Map<String, dynamic>.from(row['payload'] as Map),
                scope: scope,
              );
            }
          },
        ),
        if (family != null)
          for (final plan in family.plans.where(
            (p) =>
                isIngredientCatalogPlan(p) &&
                ['pending', 'rejected'].contains(p['status']),
          ))
            FamilyIngredientPlanCard(
              plan: plan,
              onRetry: creator != null && widget.enabled
                  ? () => create(
                      creator,
                      initial: familyIngredientDraftFromValues(
                        (plan['values'] as Map)['ingredient'] as Map,
                      ),
                    )
                  : null,
            ),
        for (final row in widget.rows.where(
          (r) =>
              !widget.searchOnly &&
              r['kind'] == 'ingredients' &&
              r['deleted'] != true,
        ))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: IngredientListItem(
              ingredient: familyIngredientView(row),
              onTap: () => preview(
                Map<String, dynamic>.from(row['payload'] as Map),
                scope: scope,
              ),
            ),
          ),
      ],
    );
  }
}
