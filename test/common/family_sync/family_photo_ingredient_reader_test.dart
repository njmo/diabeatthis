import 'package:diabeatthis/common/family_sync/child_ingredient_search_repository.dart';
import 'package:diabeatthis/common/family_sync/photo/family_photo_ingredient_reader.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_child_ingredient_reader.dart';

void main() {
  test('typed photo review rejects a changed published ingredient', () async {
    var carbs = 12;
    Map<String, dynamic> ingredient() => {
      'kind': 'ingredients',
      'id': '2',
      'payload': {
        'id': 2,
        'name': 'Bread',
        'carbs_per_100g': carbs,
        'fat_per_100g': 1,
        'protein_per_100g': 2,
        'fiber_per_100g': 3,
      },
    };
    final reader = FamilyPhotoIngredientReader.published(
      readCatalog: () async => [ingredient()],
      readIngredient: (_) async => ingredient(),
      isCurrent: () => true,
    );
    expect(await reader.search('Bread'), hasLength(1));
    await reader.verifyReviewedIngredients({2});
    carbs = 14;
    await expectLater(reader.verifyReviewedIngredients({2}), throwsStateError);
  });

  test(
    'photo search only loads versions for selected child ingredients',
    () async {
      final requests = <Map<String, dynamic>>[];
      var source = 'source';
      var carbs = 12;
      Map<String, dynamic> ingredient(int id) => {
        'kind': 'ingredients',
        'id': '$id',
        'revision': 4,
        'payload': {
          'name': 'Bread $id',
          'carbs_per_100g': carbs,
          'fat_per_100g': 1,
          'protein_per_100g': 2,
          'fiber_per_100g': 3,
        },
      };
      final reader = FamilyPhotoIngredientReader(
        ChildIngredientSearchRepository(
          reader: TestChildIngredientReader(
            source: () => source,
            onPrefix: (prefix, after) {
              requests.add({'prefix': prefix});
              return [ingredient(1), ingredient(2)];
            },
            onEntity: (kind, id) {
              requests.add({'kind': kind, 'id': id});
              return ingredient(id as int);
            },
          ),
          caregiverUid: 'parent',
          childUid: 'child',
          isCurrent: () => true,
        ),
        source,
      );

      expect(requests, isEmpty);
      expect(await reader.search('Bread'), hasLength(2));
      expect((await reader.get(2)).carbsPer100g, 12);
      expect(requests, [
        {'prefix': 'bread'},
      ]);
      await reader.verifyReviewedIngredients({3});
      expect(requests, hasLength(1));
      await reader.verifyReviewedIngredients({2});
      expect(requests.last, {'kind': 'ingredients', 'id': 2});
      carbs = 14;
      await expectLater(
        reader.verifyReviewedIngredients({2}),
        throwsStateError,
      );
      carbs = 12;
      source = 'another-source';
      await expectLater(
        reader.verifyReviewedIngredients({2}),
        throwsStateError,
      );
    },
  );
}
