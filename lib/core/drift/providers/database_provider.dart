import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/app_mode/application_permissions.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family_sync/create_caregiver_ingredient_use_case.dart';
import '../../../common/family_sync/family_access_scope.dart';
import '../../../common/family_sync/family_planning_controller.dart';
import '../../../common/family_sync/family_planning_session_provider.dart';
import '../../../common/family_sync/mirrored_database.dart';
import '../../../common/family_sync/remote_database_provider.dart';
import '../../../common/family_sync/synchronized_remote_database.dart';
import '../../../common/family_sync/typed_family_mirror_ui_provider.dart';
import '../../../common/meal/drift_meal_write_port.dart';
import '../../../common/meal/meal_write_port.dart';
import '../../data_sources/firestore/firestore_published_dashboard_meals.dart';
import '../../data_sources/firestore/firestore_published_ingredients.dart';
import '../../domain/activity_catalog_reader.dart';
import '../../domain/database.dart';
import '../database_impl.dart';
import '../drift_activity_catalog_reader.dart';

part 'database_provider.g.dart';

/// Injected by the child UI once the new publisher owns publication.
final databaseMirrorPublicationProvider = Provider<MirrorPublication?>(
  (ref) => ref.watch(typedFamilyMirrorUiRuntimeProvider),
);

final localMealWritePortProvider = Provider<MealWritePort>(
  (ref) => DriftMealWritePort(ref.watch(databaseProvider)),
);

final _mirroredDatabaseProvider = Provider<MirroredDatabase?>((ref) {
  final remote = ref.watch(databaseMirrorPublicationProvider);
  if (remote == null) return null;
  return MirroredDatabase(
    local: ref.watch(_databaseAdapterProvider(patientDatabaseScope)),
    localMeals: ref.watch(localMealWritePortProvider),
    remote: remote,
  );
});

typedef ApplicationDatabaseScope = ({
  ApplicationDeviceMode role,
  FamilyPlanningController? family,
  String? uid,
  String? child,
  String? source,
});

const patientDatabaseScope = (
  role: ApplicationDeviceMode.patient,
  family: null,
  uid: null,
  child: null,
  source: null,
);

final appDatabaseScopeProvider = Provider<ApplicationDatabaseScope>((ref) {
  final role = ref.watch(applicationDeviceModeProvider).requireValue;
  if (role == ApplicationDeviceMode.patient) return patientDatabaseScope;

  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final family = ref.watch(
    familyPlanningSessionProvider((
      uid: uid,
      home: true,
      mealId: null,
      context: false,
    )),
  );
  final selection = (
    role: role,
    family: family,
    uid: uid,
    child: family.owner,
    source: family.source,
  );
  void onScopeChanged() {
    if (family.owner != selection.child || family.source != selection.source) {
      ref.invalidateSelf();
    }
  }

  family.addListener(onScopeChanged);
  ref.onDispose(() => family.removeListener(onScopeChanged));
  return selection;
}, dependencies: const []);

/// The storage adapter for the selected role and family scope.
final _databaseAdapterProvider = Provider.autoDispose
    .family<Database, ApplicationDatabaseScope>((ref, selection) {
      if (selection.role == ApplicationDeviceMode.patient) {
        return ref.watch(databaseProvider);
      }
      final family = FamilyAccessScope.pinned(
        selection.family!,
        uid: selection.uid,
        owner: selection.child,
        source: selection.source,
      );
      final current = family.isCurrent;
      void onScopeChanged() {
        if (family.isCurrent != current) ref.invalidateSelf();
      }

      if (!family.family.disposed) {
        family.family.addListener(onScopeChanged);
        ref.onDispose(() => family.family.removeListener(onScopeChanged));
      }
      if (!current) return SynchronizedRemoteDatabase(family, null);
      final permissions = ref.watch(permissionsForRoleProvider(selection.role));
      final creator = permissions.canCreateIngredient
          ? ref
                .watch(
                  caregiverIngredientCreatorProvider((
                    uid: family.uid!,
                    child: family.owner!,
                    source: family.source!,
                  )),
                )
                .asData
                ?.value
          : null;
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      bool isCurrent() =>
          family.isCurrent && remote?.currentUid() == family.uid;
      final typed = remote != null && remote.canPublish
          ? remote.firestore
          : null;
      final published = typed != null
          ? FirestorePublishedDashboardMeals(
              typed,
              memberUid: family.uid!,
              child: family.owner!,
              source: family.source!,
              isCurrent: isCurrent,
            )
          : null;
      return SynchronizedRemoteDatabase(
        family,
        creator,
        watchPublishedDashboardMeals: published?.watch,
        readPublishedIngredientCatalog: typed == null
            ? null
            : FirestorePublishedIngredients(
                typed,
                memberUid: family.uid!,
                child: family.owner!,
                source: family.source!,
                isCurrent: isCurrent,
              ).readCatalog,
      );
    });

/// The child meal providers also run in the monitoring isolate, outside any
/// caregiver database scope.
final patientAppDatabaseProvider = Provider<Database>(
  (ref) =>
      ref.watch(_mirroredDatabaseProvider) ??
      ref.watch(_databaseAdapterProvider(patientDatabaseScope)),
);

/// Read and write entry point for application use cases.
final primaryDatabaseProvider = Provider<Database>((ref) {
  final scope = ref.watch(appDatabaseScopeProvider);
  return scope.role == ApplicationDeviceMode.caregiver
      ? ref.watch(_databaseAdapterProvider(scope))
      : ref.watch(patientAppDatabaseProvider);
}, dependencies: [appDatabaseScopeProvider]);

/// Keeps a long-lived form bound to the family that opened it.
final familyMealCreatorForScopeProvider = Provider.autoDispose
    .family<
      FamilyMealCreator,
      ({
        FamilyPlanningController family,
        String? uid,
        String? child,
        String? source,
      })
    >((ref, scope) {
      return ref.watch(
            _databaseAdapterProvider((
              role: ApplicationDeviceMode.caregiver,
              family: scope.family,
              uid: scope.uid,
              child: scope.child,
              source: scope.source,
            )),
          )
          as FamilyMealCreator;
    });

final mealWriterProvider = Provider<MealWriter>(
  (ref) => ref.watch(_mirroredDatabaseProvider) ?? ref.watch(databaseProvider),
);

final mealWritePortProvider = Provider<MealWritePort>(
  (ref) =>
      ref.watch(_mirroredDatabaseProvider) ??
      ref.watch(localMealWritePortProvider),
);

final activityCatalogReaderProvider = Provider<ActivityCatalogReader>(
  (ref) => DriftActivityCatalogReader(ref.watch(databaseProvider)),
);

@Riverpod(keepAlive: true)
DatabaseImpl database(Ref ref) {
  final db = DatabaseImpl();

  ref.onDispose(() {
    db.close();
  });

  return db;
}
