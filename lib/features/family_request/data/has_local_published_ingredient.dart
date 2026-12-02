import 'package:drift/drift.dart';

/// Whether ingredient [id] published from [sourceId] exists on this phone.
///
/// The numeric id is valid only in the database that published it. On another
/// phone it may be missing or belong to a different product.
Future<bool> hasLocalPublishedIngredient(
  GeneratedDatabase db, {
  required String ownerUid,
  required Object? sourceId,
  required int id,
}) async {
  if (sourceId is! String) return false;
  final row = await db
      .customSelect(
        'SELECT 1 FROM ingredient JOIN family_sync_identity AS identity '
        'ON identity.singleton=1 AND identity.owner_uid=? '
        'AND identity.source_id=? WHERE ingredient.id=?',
        variables: [Variable(ownerUid), Variable(sourceId), Variable(id)],
      )
      .getSingleOrNull();
  return row != null;
}
