import '../../../core/drift/database_impl.dart';
import '../../../core/drift/family_sync/typed_family_mirror_store.dart';

Future<bool> isDecisionMealConfirmed(
  DatabaseImpl db, {
  required String ownerUid,
  required String sourceId,
  required int mealId,
}) async =>
    await confirmedDecisionMealConsentRevision(
      db,
      ownerUid: ownerUid,
      sourceId: sourceId,
      mealId: mealId,
    ) !=
    null;

Future<int?> confirmedDecisionMealConsentRevision(
  DatabaseImpl db, {
  required String ownerUid,
  required String sourceId,
  required int mealId,
}) async => (await confirmedDecisionMealBinding(
  db,
  ownerUid: ownerUid,
  sourceId: sourceId,
  mealId: mealId,
))?.consentRevision;

Future<({String mirrorId, String token, int consentRevision})?>
confirmedDecisionMealBinding(
  DatabaseImpl db, {
  required String ownerUid,
  required String sourceId,
  required int mealId,
}) async {
  final store = TypedFamilyMirrorStore(db);
  final scope = await store.readScope(ownerUid);
  if (scope == null || scope.sourceId != sourceId) return null;
  final confirmed = await store.confirmedMealVersion(scope, mealId);
  if (confirmed == null) return null;
  return (
    mirrorId: confirmed.mirrorId,
    token: confirmed.token,
    consentRevision: scope.consentRevision,
  );
}
