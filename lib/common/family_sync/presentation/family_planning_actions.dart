import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/data_sources/firestore/firestore_published_ingredients.dart';
import '../../../core/domain/database.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../app_mode/application_permissions.dart';
import '../../l10n/language.dart';
import '../../planning/firebase_planning_repository.dart';
import '../../planning/planning_repository_provider.dart';
import '../../routing/form_bottom_sheet_route.dart';
import '../../widgets/responsive_bottom_sheet.dart';
import '../create_caregiver_ingredient_use_case.dart';
import '../family_access_scope.dart';
import '../family_planning_controller.dart';
import '../family_planning_session_provider.dart';
import '../family_published_ingredient_catalog_provider.dart';
import '../photo/family_photo_ingredient_reader.dart';
import '../remote_database_provider.dart';
import 'family_activity_plan_form.dart';
import 'family_meal_photo_page.dart';
import 'family_meal_plan_form.dart';
import 'family_scope_guard.dart';

enum FamilyPlanningPurpose { createMeal, planMealFromPhoto, planActivity }

class FamilyPlanningActions {
  const FamilyPlanningActions(this.context, this.ref, this.controller);

  final BuildContext context;
  final WidgetRef ref;
  final FamilyPlanningController controller;

  static Future<void> open(
    BuildContext context,
    WidgetRef ref,
    String? uid,
    Future<void> Function(FamilyPlanningActions) action, {
    required FamilyPlanningPurpose purpose,
  }) async {
    if (uid == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(context.lang.familyPlanWaitingForChild)),
      );
      return;
    }
    final config = ref.read(remoteDatabaseConfigProvider);
    final typed = ref.read(remoteDatabaseProvider(config))?.canPublish == true;
    final provider = typed
        ? switch (purpose) {
            FamilyPlanningPurpose.createMeal =>
              familyMealCreationSessionProvider(uid),
            FamilyPlanningPurpose.planMealFromPhoto =>
              familyIngredientCatalogSessionProvider(uid),
            FamilyPlanningPurpose.planActivity =>
              familyActivityHistorySessionProvider(uid),
          }
        : familyPlanningSessionProvider((
            uid: uid,
            home: false,
            mealId: null,
            context: false,
          ));
    final listener = ref.listenManual(provider, (_, _) {});
    try {
      final controller = listener.read();
      final progress = ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(context.lang.uiLoadingMealsAndActivities),
          duration: const Duration(seconds: 12),
        ),
      );
      try {
        await controller.refreshAndWait().timeout(const Duration(seconds: 12));
      } on TimeoutException {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(context.lang.familyDataRefreshFailed)),
          );
        }
        return;
      } finally {
        if (context.mounted) progress?.close();
      }
      if (!context.mounted) return;
      if (!controller.complete || !FamilyAccessScope(controller).isCurrent) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(context.lang.familyDataRefreshFailed)),
        );
        return;
      }
      await action(FamilyPlanningActions(context, ref, controller));
    } finally {
      listener.close();
    }
  }

  Widget _mealDatabaseForm(
    FamilyAccessScope scope,
    Widget Function(FamilyMealCreator) build,
  ) {
    return Consumer(
      builder: (context, ref, _) {
        final database = ref.watch(
          familyMealCreatorForScopeProvider((
            family: scope.family,
            uid: scope.uid,
            child: scope.owner,
            source: scope.source,
          )),
        );
        return build(database);
      },
    );
  }

  Future<void> _withDomainWriter(
    FamilyAccessScope scope,
    Future<void> Function() open,
  ) async {
    scope.requireCurrent();
    final provider = caregiverIngredientCreatorProvider((
      uid: scope.uid!,
      child: scope.owner!,
      source: scope.source!,
    ));
    final keepAlive = ref.listenManual(provider, (_, _) {});
    try {
      final writer = await ref.read(provider.future);
      if (!context.mounted || !scope.isCurrent) return;
      if (writer == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.familyPlanWaitingForChild)),
        );
        return;
      }
      await open();
    } finally {
      keepAlive.close();
    }
  }

  Future<void> planFromPhoto() async {
    if (!ref.read(permissionsProvider).canCreateMeal) return;
    final scope = FamilyAccessScope(controller);
    if (!controller.complete || !scope.isCurrent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.familyPlanWaitingForChild)),
      );
      return;
    }
    final uid = scope.uid!, source = scope.source!;
    final config = ref.read(remoteDatabaseConfigProvider);
    final remote = ref.read(remoteDatabaseProvider(config));
    if (remote == null) throw StateError('Family database unavailable');
    final published = FirestorePublishedIngredients(
      remote.firestore,
      memberUid: uid,
      child: scope.owner!,
      source: source,
      isCurrent: () => scope.isCurrent && remote.currentUid() == uid,
    );
    final provider = familyPublishedIngredientCatalogProvider((
      uid: uid,
      child: scope.owner!,
      source: source,
    ));
    final ingredients = FamilyPhotoIngredientReader.published(
      readCatalog: () => ref.read(provider.future),
      readIngredient: published.readIngredient,
      isCurrent: published.isCurrent,
    );
    final subscription = ref.listenManual(provider, (_, _) {});
    try {
      await _withDomainWriter(scope, () async {
        final photo = _mealDatabaseForm(scope, (database) {
          final repository = FirebasePlanningRepository(
            submit: (_, _, values) async {
              scope.requireCurrent(complete: false);
              await ingredients.verifyReviewedIngredients(
                (values['ingredients'] as List)
                    .map((item) => (item as Map)['ingredientId'])
                    .whereType<int>()
                    .toSet(),
              );
              scope.requireCurrent(complete: false);
              await database.createFamilyMeal(values);
            },
          );
          return ProviderScope(
            overrides: [
              planningRepositoryProvider.overrideWithValue(repository),
            ],
            child: FamilyMealPhotoPage(
              ingredients: ingredients,
              supportsIngredientDraftWrites: true,
            ),
          );
        });
        await showFormBottomSheet<void>(
          context,
          FamilyScopeGuard(scope: scope, child: photo),
        );
      });
    } finally {
      subscription.close();
    }
  }

  Future<void> edit(
    String type, {
    int? targetId,
    Map<String, dynamic>? initial,
    FamilyPlanningController? planning,
  }) async {
    if (!ref.read(permissionsProvider).canSubmitFamilyPlan(type)) return;
    final config = ref.read(remoteDatabaseConfigProvider);
    final typed = ref.read(remoteDatabaseProvider(config))?.canPublish == true;
    final typedOccurrenceEdit =
        typed &&
        const {
          'confirmActivity',
          'skipActivity',
          'moveActivity',
          'recordActivityHistory',
        }.contains(type);
    if (type == 'recordActivityHistory' && !typedOccurrenceEdit) return;
    final typedActivity =
        typedOccurrenceEdit ||
        typed && const {'planActivity', 'logActivity'}.contains(type);
    final typedMealCreation = typed && type == 'createMeal';
    final typedMealEdit = typed && type == 'updateMeal';
    if (planning == null && typedActivity && !this.controller.activityHistory) {
      final openScope = FamilyAccessScope(this.controller);
      final occurrenceKey = 'activityOccurrences/$targetId';
      final openedOccurrence = this.controller.rows[occurrenceKey];
      await withFullPlanning((history) async {
        if (typedOccurrenceEdit) {
          final currentOccurrence = history.rows[occurrenceKey];
          if (!openScope.matches(history) ||
              openedOccurrence?['changeToken'] is! String ||
              currentOccurrence?['changeToken'] !=
                  openedOccurrence?['changeToken'] ||
              currentOccurrence?['mirrorId'] != openedOccurrence?['mirrorId']) {
            if (context.mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(content: Text(context.lang.familyDataRefreshFailed)),
              );
            }
            return;
          }
        }
        await edit(
          type,
          targetId: targetId,
          initial: initial,
          planning: history,
        );
      }, activityOnly: true);
      return;
    }
    if (planning == null &&
        (typedMealCreation || typedMealEdit) &&
        this.controller.view?.call()['view'] != 'mealPlanning') {
      await withFullPlanning(
        (meals) =>
            edit(type, targetId: targetId, initial: initial, planning: meals),
        mealCreation: true,
      );
      return;
    }
    if (planning == null &&
        !typedActivity &&
        !typedMealCreation &&
        (this.controller.view != null ||
            this.controller.pagedMealHistory ||
            this.controller.activityHistory)) {
      await withFullPlanning((full) {
        if (type == 'updateMeal' && targetId != null) {
          final payload = full.rows['meals/$targetId']?['payload'] as Map?;
          if (payload?['status'] != 'planned' ||
              full.locked('meals', targetId) ||
              familyMealHasUnresolvedWeights(full, targetId)) {
            return Future<void>.value();
          }
          initial = mealValues(payload!, planning: full);
        }
        return edit(type, targetId: targetId, initial: initial, planning: full);
      });
      return;
    }
    final controller = planning ?? this.controller;
    final uid = controller.uid, source = controller.source;
    if (uid == null ||
        source == null ||
        !controller.complete ||
        controller.failed) {
      return;
    }
    final rows = controller.rows.values.toList();
    final scope = FamilyAccessScope(controller);
    Map<String, Object?>? mealEdit;
    if (typedMealEdit) {
      final row = controller.rows['meals/$targetId'];
      final payload = row?['payload'] as Map?;
      final mirrorId = row?['mirrorId'];
      final token = row?['changeToken'];
      if (targetId == null ||
          payload?['status'] != 'planned' ||
          mirrorId is! String ||
          token is! String ||
          controller.locked('meals', targetId) ||
          familyMealHasUnresolvedWeights(controller, targetId)) {
        return;
      }
      mealEdit = {'id': targetId, 'mirrorId': mirrorId, 'changeToken': token};
      initial = mealValues(payload!, planning: controller);
    }
    final occurrence = typedOccurrenceEdit
        ? controller.rows['activityOccurrences/$targetId']
        : null;
    final mirrorId = occurrence?['mirrorId'];
    final changeToken = occurrence?['changeToken'];
    Future<void> send(Map<String, dynamic> values, {String? operation}) async {
      scope.requireCurrent();
      final command = operation ?? type;
      if (typedOccurrenceEdit ||
          typed && const {'planActivity', 'logActivity'}.contains(command)) {
        final writer = await ref.read(
          caregiverIngredientCreatorProvider((
            uid: uid,
            child: scope.owner!,
            source: source,
          )).future,
        );
        if (writer == null) throw StateError('Activity creation unavailable');
        var payload = values;
        if (typedOccurrenceEdit) {
          if (targetId == null ||
              mirrorId is! String ||
              changeToken is! String) {
            throw StateError('Activity occurrence version unavailable');
          }
          payload = {
            ...values,
            'action': command,
            'edit': {
              'id': targetId,
              'mirrorId': mirrorId,
              'changeToken': changeToken,
            },
          };
        }
        final confirmed = await writer.createActivitySession(
          scope,
          payload,
          scheduled: typedOccurrenceEdit || command == 'planActivity',
        );
        if (typedOccurrenceEdit && confirmed != targetId) {
          throw StateError('Unexpected activity occurrence confirmation ID');
        }
        return;
      }
      await controller.submit(
        type: command,
        targetId: targetId,
        values: values,
        baseRows: rows,
        expectedSource: source,
        expectedUid: uid,
      );
    }

    if (type == 'confirmActivity' || type == 'skipActivity') {
      final accepted =
          type == 'confirmActivity' ||
          (await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: Text(context.lang.activityScheduleNo),
                  content: Text(context.lang.familyPlanPendingExplanation),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(
                        MaterialLocalizations.of(context).cancelButtonLabel,
                      ),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(context.lang.familyPlanSend),
                    ),
                  ],
                ),
              )) ==
              true;
      if (accepted) {
        try {
          if (typedOccurrenceEdit) {
            await _withDomainWriter(scope, () => send({}));
          } else {
            await send({});
          }
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(context.lang.familyPlanFailed)),
            );
          }
        }
      }
      return;
    }
    if (!context.mounted) return;
    if (type.endsWith('Meal')) {
      Future<void> showMeal(Widget form) => showFormBottomSheet<void>(
        context,
        FamilyScopeGuard(scope: scope, child: form),
      );
      if (type == 'createMeal' || typedMealEdit) {
        await _withDomainWriter(
          scope,
          () => showMeal(
            _mealDatabaseForm(
              scope,
              (database) => FamilyMealPlanForm(
                rows: rows,
                initial: initial,
                supportsIngredientDraftWrites: true,
                onSubmit: (values) async {
                  final id = await database.createFamilyMeal({
                    ...values,
                    if (mealEdit != null) 'edit': mealEdit,
                  });
                  if (typedMealEdit && id != targetId) {
                    throw StateError('Unexpected meal confirmation ID');
                  }
                },
              ),
            ),
          ),
        );
      } else {
        await showMeal(
          FamilyMealPlanForm(rows: rows, initial: initial, onSubmit: send),
        );
      }
      return;
    }
    Future<void> openActivity() => showResponsiveBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      isDismissible: false,
      enableDrag: false,
      builder: (context) => FamilyScopeGuard(
        scope: scope,
        child: FamilyActivityPlanForm(
          operation: type,
          targetId: targetId,
          rows: rows,
          initial: initial,
          moveOnly: type == 'moveActivity',
          onSubmit: send,
          onActivitySubmit: (operation, values) =>
              send(values, operation: operation),
        ),
      ),
    );
    if (typedActivity) {
      await _withDomainWriter(scope, openActivity);
    } else {
      await openActivity();
    }
  }

  Map<String, dynamic> mealValues(
    Map payload, {
    FamilyPlanningController? planning,
  }) => {
    'name': payload['name'],
    'category': payload['category'] ?? 'lunch',
    'notes': payload['notes'] ?? '',
    'plannedAt': payload['planned_at'],
    'plannedDay': payload['planned_at'] == null ? payload['planned_day'] : null,
    'ingredients': [
      for (final row
          in (planning ?? controller)
              .ofKind('mealIngredients')
              .where((r) => (r['payload'] as Map)['meal_id'] == payload['id']))
        {
          'ingredientId': (row['payload'] as Map)['ingredient_id'],
          'catalogId': null,
          'catalogRevision': null,
          'grams':
              ((row['payload'] as Map)['amount'] as num) *
              (((row['payload'] as Map)['grams_per_portion_used'] as num?) ??
                  1),
        },
    ],
  };

  Future<void> withFullPlanning(
    Future<void> Function(FamilyPlanningController) action, {
    bool activityOnly = false,
    bool mealCreation = false,
  }) async {
    final original = FamilyAccessScope(controller);
    if (!original.isCurrent) return;
    final listener = ref.listenManual(
      activityOnly
          ? familyActivityHistorySessionProvider(original.uid)
          : mealCreation
          ? familyMealCreationSessionProvider(original.uid)
          : familyPlanningSessionProvider((
              uid: original.uid,
              home: false,
              mealId: null,
              context: false,
            )),
      (_, _) {},
    );
    try {
      final full = listener.read();
      await full.refreshAndWait();
      if (!context.mounted || !original.isCurrent) return;
      if (full.complete && original.matches(full)) {
        await action(full);
      } else {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(context.lang.familyDataRefreshFailed)),
        );
      }
    } finally {
      listener.close();
    }
  }
}

bool familyMealHasUnresolvedWeights(FamilyPlanningController family, int id) =>
    family.ofKind('mealIngredients').any((row) {
      final item = row['payload'] as Map;
      return item['meal_id'] == id && item['grams_per_portion_used'] == null;
    });
