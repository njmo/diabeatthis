import 'package:diabeatthis/common/family_sync/family_mirror_status.dart';
import 'package:diabeatthis/common/family_sync/presentation/child_family_cloud_ribbon.dart';
import 'package:diabeatthis/common/family_sync/record_family_cloud_connection.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'typed status follows current consent and acknowledged records',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement(
        'UPDATE family_sync_identity SET enabled=1, enabled_revision=1',
      );
      final store = TypedFamilyMirrorStore(db);
      final scope = (await store.readScope('child'))!;
      expect(
        await store.activateTransport(scope, isCurrentAccount: () => true),
        isTrue,
      );
      await recordFamilyCloudConnection(db, 'child', false);
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.waiting,
      );
      await db.into(db.meal).insert(MealCompanion.insert(name: 'Lunch'));
      final batch = await store.pending(scope, limit: 1000);
      expect(batch, isNotEmpty);
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.syncing,
      );
      for (final change in batch) {
        expect(await store.acknowledge(scope, change), isTrue);
      }
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.synchronized,
      );
      await store.disableSharing('child');
      expect((await readChildFamilyCloudState(db)).enabled, isFalse);
    },
  );

  test(
    'stored legacy upload errors do not mask a recovered receive connection',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await FamilyMirrorOutbox(db).bindOwner('child');
      await db.customStatement('UPDATE family_sync_identity SET enabled=1');
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.syncing,
      );
      await recordFamilyCloudConnection(db, 'child', false);
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.failed,
      );
      await db.customStatement(
        'ALTER TABLE family_sync_identity ADD COLUMN last_error TEXT',
      );
      await db.customStatement(
        "UPDATE family_sync_identity SET last_error='old upload error'",
      );
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.failed,
      );
      await recordFamilyCloudConnection(db, 'foreign', true);
      expect(
        (await readChildFamilyCloudState(db)).status,
        FamilyMirrorStatus.failed,
      );
      await recordFamilyCloudConnection(db, 'child', true);
      expect(
        (await readChildFamilyCloudState(db)).status,
        isNot(FamilyMirrorStatus.failed),
      );
    },
  );
}
