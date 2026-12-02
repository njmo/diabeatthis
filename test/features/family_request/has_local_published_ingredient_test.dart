import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/features/family_request/data/has_local_published_ingredient.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('opens only an ingredient of the database that published it', () async {
    final db = DatabaseImpl(NativeDatabase.memory());
    addTearDown(db.close);
    final id = await db
        .into(db.ingredient)
        .insert(
          IngredientCompanion.insert(
            name: 'Sok',
            carbsPer100g: 10,
            fatPer100g: 0,
            fiberPer100g: 0,
            proteinPer100g: 0,
            nutritionConfidence: 1,
          ),
        );
    final source =
        (await db
                .customSelect('SELECT source_id FROM family_sync_identity')
                .getSingle())
            .read<String>('source_id');
    Future<bool> check({String? from, int? ingredient}) =>
        hasLocalPublishedIngredient(
          db,
          ownerUid: 'child',
          sourceId: from ?? source,
          id: ingredient ?? id,
        );

    expect(await check(), isFalse, reason: 'phone is not bound to an account');
    await db.customStatement(
      "UPDATE family_sync_identity SET owner_uid='child'",
    );
    expect(await check(), isTrue);
    expect(await check(from: 'another-phone'), isFalse);
    expect(await check(ingredient: id + 1), isFalse);
  });
}
