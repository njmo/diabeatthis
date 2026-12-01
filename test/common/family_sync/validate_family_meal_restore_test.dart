import 'package:diabeatthis/common/family_sync/family_restore_manifest.dart';
import 'package:diabeatthis/common/family_sync/validate_family_meal_restore.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/family_sync/export_family_meal_restore.dart';
import '../../helpers/family_mirror_outbox.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'validates a meal export in staging and rejects invalid records',
    () async {
      const channel = MethodChannel('flutter_foreground_task/methods');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final foregroundCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        foregroundCalls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final source = DatabaseImpl(NativeDatabase.memory());
      late final String sourceId;
      late final ({
        FamilyRestoreManifest manifest,
        RestoreRows rows,
        int omittedLocalWizardLinks,
      })
      export;
      try {
        sourceId = await FamilyMirrorOutbox(source).bindOwner('child');
        await source.customStatement(
          "INSERT INTO meal (id, name) VALUES (1, 'Lunch')",
        );
        await source.mealDao.updateMealStatus(1, 'eating');
        export = await exportFamilyMealRestore(
          source,
          ownerUid: 'child',
          generationId: 'one',
        );
      } finally {
        await source.close();
      }

      Future<void> verify(FamilyRestoreManifest manifest, RestoreRows rows) =>
          validateFamilyMealRestore(
            manifest: manifest,
            rows: rows,
            expectedSourceId: sourceId,
            expectedGenerationId: 'one',
          );

      FamilyRestoreManifest capture(RestoreRows rows) =>
          FamilyRestoreManifest.capture(
            schemaVersion: export.manifest.schemaVersion,
            sourceId: sourceId,
            generationId: 'one',
            rows: rows,
          );

      await verify(export.manifest, export.rows);
      expect(foregroundCalls, isEmpty);
      await expectLater(
        validateFamilyMealRestore(
          manifest: export.manifest,
          rows: export.rows,
          expectedSourceId: 'different-source',
          expectedGenerationId: 'one',
        ),
        throwsFormatException,
      );

      final orphaned = {...export.rows, 'meal': <Map<String, Object?>>[]};
      await expectLater(verify(capture(orphaned), orphaned), throwsStateError);

      final unknownField = {
        ...export.rows,
        'meal': [
          {...export.rows['meal']!.single, 'is_synced': 1},
        ],
      };
      await expectLater(
        verify(capture(unknownField), unknownField),
        throwsFormatException,
      );
    },
  );
}
