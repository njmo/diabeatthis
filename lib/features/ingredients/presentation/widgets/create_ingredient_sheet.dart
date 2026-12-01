import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../common/l10n/language.dart';
import '../../../../common/nutrition/confidence_level.dart';
import '../../../../common/planning/family_ingredient_draft_values.dart';
import '../../../../common/routing/form_route_guard.dart';
import '../../../../common/widgets/bottom_sheet_step_header.dart';
import '../../../../common/widgets/keyboard_aware_bottom_sheet.dart';
import '../../../../common/widgets/responsive_bottom_sheet.dart';
import '../../../../common/widgets/sheet_choice_tile.dart';
import '../../../meals/data/providers/ingredient_flow_form_providers.dart';
import '../../application/create_ingredient_use_case.dart';
import '../../data/drafts/ingredient_draft.dart';
import '../../data/icons/food_icon_assets.dart';
import '../../data/providers/ingredient_photo_scan_capture_provider.dart';
import '../../data/providers/ingredient_provider.dart';
import '../controllers/ingredient_photo_scan_controller.dart';
import '../controllers/seeded_ingredient_draft_notifier.dart';
import 'ingredient_form.dart';
import 'ingredient_photo_scan.dart';

Future<void> showCreateIngredientSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final creator = ref.read(createIngredientUseCaseProvider);
  await showIngredientDraftSheet(
    context,
    onSave: (draft) async {
      await creator(draft);
    },
  );
}

enum IngredientCreationStage { method, photos, form }

/// Edits a draft or saves it through the database selected by the caller.
Future<IngredientDraft?> showIngredientDraftSheet(
  BuildContext context, {
  IngredientDraft? initial,
  String? confirmLabel,
  FormRouteGuard? routeGuard,
  bool sharedWithChild = false,
  Future<void> Function(IngredientDraft)? onSave,
}) {
  final guard = routeGuard ?? formRouteGuardOf(context);
  return showResponsiveBottomSheet<IngredientDraft>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => guard(
      ProviderScope(
        overrides: [
          ingredientDraftProvider.overrideWith(
            () => SeededIngredientDraftNotifier(
              initial ?? _emptyIngredientDraft(),
            ),
          ),
          ingredientFormKeyProvider.overrideWith(
            (ref) => GlobalKey<FormState>(),
          ),
          ingredientPhotoScanCaptureControllerProvider.overrideWith(
            IngredientPhotoScanCaptureController.new,
          ),
          ingredientPhotoScanControllerProvider.overrideWith(
            IngredientPhotoScanController.new,
          ),
        ],
        child: CreateIngredientSheet(
          initialStage: initial == null
              ? IngredientCreationStage.method
              : IngredientCreationStage.form,
          confirmLabel: confirmLabel,
          sharedWithChild: sharedWithChild,
          onSave: onSave,
        ),
      ),
    ),
  );
}

IngredientDraft _emptyIngredientDraft({bool reference = false}) =>
    IngredientDraft.draft(
      name: '',
      carbsPer100g: 0,
      fatPer100g: 0,
      fiberPer100g: 0,
      proteinPer100g: 0,
      nutritionConfidence: reference ? ConfidenceLevel.low.toDouble01() : 0.25,
      isReference: reference,
    );

class CreateIngredientSheet extends HookConsumerWidget {
  const CreateIngredientSheet({
    super.key,
    this.initialStage = IngredientCreationStage.method,
    this.confirmLabel,
    this.sharedWithChild = false,
    this.onSave,
  });
  final IngredientCreationStage initialStage;
  final String? confirmLabel;
  final bool sharedWithChild;
  final Future<void> Function(IngredientDraft)? onSave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = context.lang;
    final stage = useState(initialStage);
    final saving = useState(false);
    final methodsAvailable = initialStage == IngredientCreationStage.method;
    final draft = ref.read(ingredientDraftProvider.notifier);
    final scan = ref.watch(ingredientPhotoScanControllerProvider);
    final photos = ref.watch(ingredientPhotoScanCaptureControllerProvider);
    // Keep the shared draft alive while moving between stages.
    ref.watch(ingredientDraftProvider);

    void openForm(IngredientDraft value) {
      draft.overrideDraft(value);
      ref.invalidate(ingredientFormKeyProvider);
      stage.value = IngredientCreationStage.form;
    }

    void back() {
      if (stage.value == IngredientCreationStage.method || !methodsAvailable) {
        Navigator.of(context).pop();
        return;
      }
      stage.value =
          stage.value == IngredientCreationStage.form &&
              photos.hasRequiredPhotos &&
              scan.value != null
          ? IngredientCreationStage.photos
          : IngredientCreationStage.method;
    }

    Future<void> readLabel() async {
      final scanned = await ref
          .read(ingredientPhotoScanControllerProvider.notifier)
          .scanIngredient();
      if (!context.mounted || stage.value != IngredientCreationStage.photos) {
        return;
      }
      if (scanned != null) openForm(scanned);
    }

    Future<void> confirm() async {
      if (saving.value ||
          !(ref.read(ingredientFormKeyProvider).currentState?.validate() ??
              false)) {
        return;
      }
      final value = ref.read(ingredientDraftProvider);
      saving.value = true;
      try {
        if (sharedWithChild) familyIngredientDraftValues(value);
        await onSave?.call(value);
        if (!context.mounted) return;
        saving.value = false;
        Navigator.of(context).pop(value);
      } catch (error) {
        if (!context.mounted) return;
        saving.value = false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(lang.ingredientSaveFailed(error))),
        );
      }
    }

    final reviewable = scan.value?.needsReview == true;
    final body = switch (stage.value) {
      IngredientCreationStage.method => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sharedWithChild) ...[
            Text(lang.familyIngredientProposalHint),
            const SizedBox(height: 12),
          ],
          SheetChoiceTile(
            icon: Icons.add_a_photo_outlined,
            title: lang.ingredientCreatePhotos,
            subtitle: lang.ingredientCreatePhotosHint,
            onTap: () => stage.value = IngredientCreationStage.photos,
          ),
          const SizedBox(height: 10),
          SheetChoiceTile(
            icon: Icons.restaurant_menu,
            title: lang.ingredientReferenceDishTitle,
            subtitle: lang.ingredientCreateReferenceHint,
            onTap: () => openForm(_emptyIngredientDraft(reference: true)),
          ),
          const SizedBox(height: 10),
          SheetChoiceTile(
            icon: Icons.edit_outlined,
            title: lang.ingredientCreateManual,
            subtitle: lang.ingredientCreateManualHint,
            onTap: () => openForm(_emptyIngredientDraft()),
          ),
        ],
      ),
      IngredientCreationStage.photos => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const IngredientPhotoScan(),
          if (reviewable) Text(lang.ingredientScanIncompleteMessage),
        ],
      ),
      IngredientCreationStage.form => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sharedWithChild) ...[
            Text(lang.familyIngredientProposalHint),
            const SizedBox(height: 12),
          ],
          IngredientForm(
            showReferenceToggle: false,
            // Generated icons are device-local files the child cannot open.
            onIconSelected: !sharedWithChild
                ? null
                : (path) {
                    if (FoodIconAssets.contains(path)) {
                      draft.overrideDraft(
                        ref
                            .read(ingredientDraftProvider)
                            .copyWith(iconAssetPath: path),
                      );
                    }
                  },
          ),
        ],
      ),
    };
    final actions = switch (stage.value) {
      IngredientCreationStage.method => const SizedBox.shrink(),
      IngredientCreationStage.photos => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (reviewable)
            OutlinedButton(
              onPressed: () {
                final value = ref
                    .read(ingredientPhotoScanControllerProvider.notifier)
                    .draftFromCurrentResult();
                if (value != null) openForm(value);
              },
              child: Text(lang.addIngredientNext),
            ),
          FilledButton(
            onPressed: scan.isLoading || !photos.hasRequiredPhotos
                ? null
                : readLabel,
            child: Text(
              scan.isLoading
                  ? lang.addIngredientReadingData
                  : lang.addIngredientReadData,
            ),
          ),
        ],
      ),
      IngredientCreationStage.form => FilledButton(
        onPressed: saving.value ? null : confirm,
        child: Text(confirmLabel ?? lang.ingredientSaveTooltip),
      ),
    };
    return PopScope(
      canPop:
          !saving.value &&
          (stage.value == IngredientCreationStage.method || !methodsAvailable),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !saving.value) back();
      },
      child: KeyboardAwareBottomSheet(
        header: BottomSheetStepHeader(
          title: switch (stage.value) {
            IngredientCreationStage.method => lang.ingredientCreateNew,
            IngredientCreationStage.photos => lang.addIngredientFromPhotosTitle,
            IngredientCreationStage.form => lang.ingredientCreateNew,
          },
          onBack: scan.isLoading || saving.value ? null : back,
        ),
        body: KeyedSubtree(key: ValueKey(stage.value), child: body),
        actions: actions,
      ),
    );
  }
}
