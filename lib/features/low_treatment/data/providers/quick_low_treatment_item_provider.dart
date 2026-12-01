import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_riverpod/flutter_riverpod.dart' show StreamProvider;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/data_sources/firestore/family_membership_path.dart';
import '../../../../common/auth/google_authentication_providers.dart';
import '../../../../common/family_sync/firestore_family_quick_treatment.dart';
import '../../../../common/family_sync/remote_database_provider.dart';
import '../../../../core/domain/model/quick_low_treatment_item.dart';
import '../../../../core/drift/family_sync/family_mirror_identity_store.dart';
import '../../../../core/drift/mappers/ingredient_drift_mapper.dart';
import '../../../../core/drift/mappers/portion_drift_mapper.dart';
import '../../../../core/drift/providers/database_provider.dart';

part 'quick_low_treatment_item_provider.g.dart';

final _quickTreatmentSharingEnabledProvider = StreamProvider.autoDispose<bool>((
  ref,
) async* {
  final db = ref.watch(databaseProvider);
  Future<bool> enabled() async =>
      (await db
              .customSelect(
                'SELECT enabled FROM family_sync_identity WHERE singleton=1',
              )
              .getSingle())
          .read<int>('enabled') ==
      1;
  yield await enabled();
  yield* db
      .tableUpdates(const TableUpdateQuery.onTableName('family_sync_identity'))
      .asyncMap((_) => enabled())
      .distinct();
});

final quickTreatmentFamilyIdProvider = StreamProvider.autoDispose<String?>((
  ref,
) {
  final sharing = ref.watch(_quickTreatmentSharingEnabledProvider);
  if (sharing.isLoading) return const Stream.empty();
  if (sharing.hasError) return Stream.error(sharing.error!, sharing.stackTrace);
  if (sharing.asData?.value != true) return Stream.value(null);
  final config = ref.watch(remoteDatabaseConfigProvider);
  final remote = ref.watch(remoteDatabaseProvider(config));
  if (remote == null) return Stream.value(null);
  final firestore = remote.firestore;
  final account = ref.watch(googleAccountProvider);
  if (account.isLoading) return const Stream.empty();
  if (account.hasError) return Stream.error(account.error!, account.stackTrace);
  final uid = account.asData?.value?.uid;
  if (uid == null) return Stream.value(null);
  return firestore
      .doc(familyMembershipPath(uid))
      .snapshots(includeMetadataChanges: true)
      .where((snapshot) => !snapshot.metadata.isFromCache)
      .map((snapshot) {
        final binding = snapshot.data();
        return binding?['role'] == 'child'
            ? (binding?['familyId'] as String?)
            : null;
      })
      .distinct();
});

@riverpod
Stream<List<QuickLowTreatmentItem>> quickLowTreatmentItems(Ref ref) async* {
  final db = ref.watch(databaseProvider);
  final familyId = await ref.watch(quickTreatmentFamilyIdProvider.future);
  if (!ref.mounted) return;
  if (familyId == null) {
    yield* db.quickLowTreatmentItemDao.watchQuickLowTreatmentItems();
    return;
  }

  final config = ref.read(remoteDatabaseConfigProvider);
  final firestore = ref.read(remoteDatabaseProvider(config))!.firestore;
  final account = ref.read(googleAccountProvider).requireValue!;
  final source = await FamilyMirrorIdentityStore(
    db,
  ).sourceForOwner(account.uid);
  final settings = FirestoreFamilyQuickTreatment(firestore, familyId);
  yield* settings.watch(source).asyncMap((configuration) async {
    final items = configuration?.items ?? const <Map<String, Object?>>[];
    final resolved = <QuickLowTreatmentItem>[];
    for (final (index, row) in items.indexed) {
      final ingredientId = row['ingredientId'] as int;
      final ingredient = await (db.select(
        db.ingredient,
      )..where((item) => item.id.equals(ingredientId))).getSingleOrNull();
      if (ingredient == null) continue;
      final portionId = row['portionId'] as int?;
      final portion = portionId == null
          ? null
          : await (db.select(
              db.portion,
            )..where((item) => item.id.equals(portionId))).getSingleOrNull();
      final grams = portionId == null
          ? null
          : await db.portionDao.getGramsPerPortion(ingredientId, portionId);
      if (portionId != null &&
          (portion == null || grams == null || !grams.isFinite || grams <= 0)) {
        continue;
      }
      resolved.add(
        QuickLowTreatmentItem(
          id: row['id'] as int? ?? -(index + 1),
          name: row['name'] as String,
          ingredient: ingredient.toDomain(),
          portion: portion?.toDomain(),
          amount: (row['amount'] as num).toDouble(),
          sortOrder: index + 1,
          gramsPerPortion: grams,
        ),
      );
    }
    return resolved;
  });
}
