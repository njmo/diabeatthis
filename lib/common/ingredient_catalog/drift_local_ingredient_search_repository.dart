import '../../core/drift/database_impl.dart';
import 'ingredient_identity.dart';
import 'ingredient_search_item.dart';
import 'local_ingredient_search_repository.dart';
import 'rank_local_ingredients.dart';

class DriftLocalIngredientSearchRepository
    implements LocalIngredientSearchRepository {
  const DriftLocalIngredientSearchRepository(this.db);
  final DatabaseImpl db;

  @override
  Future<List<IngredientSearchItem>> search(
    String query, {
    int limit = 20,
  }) async {
    if (limit <= 0) return [];
    final rows = await db
        .customSelect(
          '''
SELECT i.id, i.name, i.brand, i.icon_asset_path, i.is_reference, o.source, o.source_id,
 o.english_name, o.display_language_code, o.source_revision, o.confidence_origin
FROM ingredient i JOIN ingredient_origin o ON o.ingredient_id = i.id
ORDER BY i.name COLLATE NOCASE, i.id
''',
          readsFrom: {db.ingredient},
        )
        .get();
    final matches = rankLocalIngredients(
      rows,
      query,
      name: (row) => row.read<String>('name'),
      brand: (row) => row.readNullable<String>('brand'),
      englishName: (row) => row.readNullable<String>('english_name'),
      limit: limit.clamp(0, 100),
      includePartialMatches: true,
    );
    return matches
        .map(
          (row) => IngredientSearchItem(
            identity: IngredientIdentity.fromJson({
              'source': row.read<String>('source'),
              'sourceId': row.read<String>('source_id'),
            }),
            name: row.read<String>('name'),
            englishName: row.readNullable<String>('english_name'),
            details: row.readNullable<String>('brand') ?? '',
            languageCode:
                row.readNullable<String>('display_language_code') ?? 'en',
            iconAssetPath: row.readNullable<String>('icon_asset_path'),
            localIngredientId: row.read<int>('id'),
            isReference: row.read<int>('is_reference') == 1,
            sourceRevision: row.readNullable<String>('source_revision'),
            nutritionConfidenceAssessed:
                row.read<String>('confidence_origin') == 'user_assessed',
          ),
        )
        .toList(growable: false);
  }
}
