import '../../../core/domain/model/ingredient.dart';
import '../../../features/meal_photo/data/meal_photo_local_ingredient_reader.dart';
import '../../ingredient_catalog/ingredient_search_item.dart';
import '../../ingredient_catalog/local_ingredient_search_repository.dart';
import '../child_ingredient_search_repository.dart';
import '../family_ingredient_search_repository.dart';
import '../presentation/models/family_ingredient_view.dart';

class FamilyPhotoIngredientReader
    implements MealPhotoLocalIngredientReader, LocalIngredientSearchRepository {
  FamilyPhotoIngredientReader(
    ChildIngredientSearchRepository child,
    this.sourceId,
  ) : _child = child,
      _publishedCatalog = null,
      _publishedIngredient = null,
      isCurrent = child.isCurrent;
  FamilyPhotoIngredientReader.published({
    required Future<List<Map<String, dynamic>>> Function() readCatalog,
    required Future<Map<String, dynamic>?> Function(int) readIngredient,
    required this.isCurrent,
  }) : _child = null,
       sourceId = null,
       _publishedCatalog = readCatalog,
       _publishedIngredient = readIngredient;

  final ChildIngredientSearchRepository? _child;
  final String? sourceId;
  final bool Function() isCurrent;
  final Future<List<Map<String, dynamic>>> Function()? _publishedCatalog;
  final Future<Map<String, dynamic>?> Function(int)? _publishedIngredient;
  final _reviewIngredients = <int, Ingredient>{};

  @override
  Future<List<IngredientSearchItem>> search(
    String query, {
    int limit = 20,
  }) async {
    final matches = (await _search(
      query,
      limit,
    )).where((match) => !match.isReference);
    return [
      for (final match in matches)
        ChildIngredientSearchItem(
          _reviewIngredients.putIfAbsent(
            match.ingredient.id,
            () => match.ingredient,
          ),
        ),
    ];
  }

  Future<List<ChildIngredientSearchItem>> _search(
    String query,
    int limit,
  ) async {
    final read = _publishedCatalog;
    if (read == null) {
      return (await _child!.search(
        query,
        limit: limit,
      )).whereType<ChildIngredientSearchItem>().toList();
    }
    final rows = await read();
    final matches = await FamilyIngredientSearchRepository(
      rows,
    ).search(query, limit: limit);
    final ingredients = {
      for (final row in rows)
        if (row['kind'] == 'ingredients' && row['deleted'] != true)
          (row['payload'] as Map)['id']: familyIngredientView(row),
    };
    return [
      for (final match in matches)
        if (ingredients[match.localIngredientId] case final ingredient?)
          ChildIngredientSearchItem(ingredient),
    ];
  }

  @override
  Future<Ingredient> get(int id) async {
    if (!isCurrent()) throw StateError('The selected child changed');
    return _reviewIngredients[id]!;
  }

  Future<void> verifyReviewedIngredients(Set<int> selectedIds) async {
    await Future.wait(
      selectedIds.where(_reviewIngredients.containsKey).map((id) async {
        final reviewed = await get(id);
        final readPublished = _publishedIngredient;
        if (readPublished != null) {
          final row = await readPublished(id);
          if (row == null || familyIngredientView(row) != reviewed) {
            throw StateError('The selected ingredient changed during review');
          }
          return;
        }
        final snapshot = await _child!.quickTreatmentEditorRows(
          ingredientId: id,
        );
        if (snapshot.sourceId != sourceId) {
          throw StateError('The selected child source changed');
        }
        final row = snapshot.rows.singleWhere(
          (row) =>
              row['kind'] == 'ingredients' &&
              row['id'] == '$id' &&
              row['deleted'] != true,
        );
        if (familyIngredientView(row) != reviewed) {
          throw StateError('The selected ingredient changed during review');
        }
      }),
    );
  }
}
