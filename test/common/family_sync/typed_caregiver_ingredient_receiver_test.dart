import 'package:diabeatthis/common/family_sync/typed_caregiver_ingredient_receiver.dart';
import 'package:diabeatthis/common/ingredient_catalog/drift_ingredient_origin_repository.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'replay returns the same ingredient and checks sharing consent',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement('''
      UPDATE family_sync_identity
      SET owner_uid='child', source_id='source', enabled=1, enabled_revision=1
      WHERE singleton=1
      ''');
      const mirrorId = 'draft_12345678901234567890';
      final receiver = TypedCaregiverIngredientReceiver(db);
      const scope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: 'source',
        consentRevision: 1,
      );
      const draft = <String, Object?>{
        'name': 'Test ingredient',
        'carbsPer100g': 12.0,
        'fatPer100g': 3.0,
        'fiberPer100g': 2.0,
        'proteinPer100g': 1.0,
        'nutritionConfidence': 1.0,
        'isReference': false,
        'carbsLabelMode': 'eu',
      };

      final id = await receiver.receive(
        scope,
        operationId: mirrorId,
        payload: draft,
      );
      expect(id, greaterThan(0));
      expect(
        await receiver.receive(scope, operationId: mirrorId, payload: draft),
        id,
      );
      await expectLater(
        receiver.receive(
          scope,
          operationId: mirrorId,
          payload: {...draft, 'name': 'Changed'},
        ),
        throwsFormatException,
      );
      expect(
        (await db.ingredientDao.getIngredientById(id)).name,
        'Test ingredient',
      );
      final mirror = TypedFamilyMirrorStore(db);
      final created = (await mirror.pending(scope, limit: 100)).singleWhere(
        (change) => change.kind == 'ingredients' && change.id == '$id',
      );
      expect(created.mirrorId, mirrorId);
      final origin = await DriftIngredientOriginRepository(db).read(id);
      expect(origin?.createdByCaregiver, isTrue);
      expect(
        (await FamilyMirrorOutbox(db).pending(limit: 100))
            .singleWhere((row) => row.kind == 'ingredients' && row.id == '$id')
            .mirrorId,
        mirrorId,
      );
      expect(await mirror.acknowledge(scope, created), isTrue);
      await db.customStatement('DELETE FROM ingredient WHERE id=?', [id]);
      final deleted = (await mirror.pending(scope, limit: 100)).singleWhere(
        (change) => change.kind == 'ingredients' && change.id == '$id',
      );
      expect(deleted.deleted, isTrue);
      expect(deleted.mirrorId, mirrorId);
      await db.customStatement('UPDATE family_sync_identity SET enabled=0');
      await expectLater(
        receiver.receive(scope, operationId: mirrorId, payload: draft),
        throwsStateError,
      );
    },
  );
}
