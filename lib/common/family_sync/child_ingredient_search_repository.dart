import '../../core/domain/model/ingredient.dart';
import '../ingredient_catalog/ingredient_identity.dart';
import '../ingredient_catalog/ingredient_search_item.dart';
import '../ingredient_catalog/ingredient_search_normalizer.dart';
import '../ingredient_catalog/local_ingredient_search_repository.dart';
import 'firestore_child_ingredient_reader.dart';
import 'presentation/models/family_ingredient_view.dart';

class ChildIngredientSearchItem extends IngredientSearchItem {
  ChildIngredientSearchItem(this.ingredient, {this.ingredientMirrorId})
    : super(
        identity: IngredientIdentity(
          source: IngredientSource.local,
          sourceId: '${ingredient.id}',
        ),
        name: ingredient.name,
        details: ingredient.brand ?? '',
        localIngredientId: ingredient.id,
        isReference: ingredient.isReference,
      );

  final Ingredient ingredient;
  final String? ingredientMirrorId;
}

class ChildIngredientSearchRepository
    implements LocalIngredientSearchRepository {
  const ChildIngredientSearchRepository({
    required this.reader,
    required this.caregiverUid,
    required this.childUid,
    required this.isCurrent,
  });

  final ChildIngredientReader reader;
  final String caregiverUid;
  final String childUid;
  final bool Function() isCurrent;

  @override
  Future<List<IngredientSearchItem>> search(
    String query, {
    int limit = 20,
  }) async {
    final terms = _words(query);
    final longest = terms.fold(
      '',
      (longest, term) => term.length > longest.length ? term : longest,
    );
    if (longest.length < 2 || limit <= 0) return [];
    if (query.length > 120) throw ArgumentError.value(query, 'query');
    final prefix = String.fromCharCodes(longest.runes.take(32));
    return _read(() async {
      final result = <IngredientSearchItem>[];
      final maximum = limit.clamp(1, 20);
      String? after;
      for (var page = 0; page < 10; page++) {
        final rows = await reader.prefix(prefix, after: after);
        for (final row in rows.where(_live)) {
          if (row['kind'] != 'ingredients') continue;
          final payload = row['payload'] as Map;
          final words = _words('${payload['name']} ${payload['brand'] ?? ''}');
          if (!terms.every(
            (term) => words.any((word) => word.startsWith(term)),
          )) {
            continue;
          }
          result.add(
            ChildIngredientSearchItem(
              familyIngredientView(row),
              ingredientMirrorId: row['documentId'] as String?,
            ),
          );
          if (result.length == maximum) return result;
        }
        if (rows.length < 40) return result;
        after = rows.last['documentId'] as String;
      }
      if ((await reader.prefix(prefix, after: after)).isNotEmpty) {
        throw StateError('Too many matching ingredient records');
      }
      return result;
    });
  }

  Future<double?> gramsPerPiece(int id) => _read(() async {
    if (id < 1) throw ArgumentError.value(id, 'id');
    if (!_live(await reader.entity('ingredients', id))) return null;
    final links = await reader.portions(id, limit: 30, includeDeleted: true);
    if (links.length >= 30) return null;
    final weights = await Future.wait(
      links.where(_live).map((row) async {
        final payload = row['payload'] as Map;
        final id = payload['portion_id'];
        final grams = payload['grams_per_portion'];
        if (id is! int || grams is! num || !grams.isFinite || grams <= 0) {
          return null;
        }
        final portion = await reader.entity('portions', id);
        if (!_live(portion)) return null;
        final name = _words(
          (portion!['payload'] as Map)['name'] as String,
        ).join(' ');
        return ['szt', 'sztuka', 'piece', 'pc'].contains(name)
            ? grams.toDouble()
            : null;
      }),
    );
    final distinct = weights.whereType<double>().toSet();
    return distinct.length == 1 ? distinct.single : null;
  });

  Future<({String sourceId, List<IngredientMirrorRow> rows})>
  quickTreatmentEditorRows({int? ingredientId}) => _read(() async {
    final (sourceId, canEdit) = await _capability();
    if (!canEdit || sourceId == null) {
      throw StateError('Quick treatment editing is unavailable');
    }
    final rows = <String, IngredientMirrorRow>{};
    void add(IngredientMirrorRow? row) {
      if (!_live(row)) return;
      rows['${row!['kind']}/${row['id']}'] = {
        for (final key in ['kind', 'id', 'payload', 'revision']) key: row[key],
      };
    }

    final dependencies = <(String, Object)>{};
    if (ingredientId != null) {
      if (ingredientId < 1) {
        throw ArgumentError.value(ingredientId, 'ingredientId');
      }
      add(await reader.entity('ingredients', ingredientId));
      if (rows.isEmpty) throw StateError('Ingredient is unavailable');
      final links = await reader.portions(ingredientId, limit: 101);
      if (links.length == 101) throw StateError('Too many portion records');
      for (final link in links.where(_live)) {
        add(link);
        dependencies.add((
          'portions',
          (link['payload'] as Map)['portion_id'] as int,
        ));
      }
    } else {
      final shortcuts = await reader.shortcuts(limit: 13);
      if (shortcuts.length == 13) {
        throw StateError('Too many quick treatment records');
      }
      for (final shortcut in shortcuts.where(_live)) {
        add(shortcut);
        final payload = shortcut['payload'] as Map;
        final ingredient = payload['ingredient_id'] as int;
        final portion = payload['portion_id'] as int?;
        dependencies.add(('ingredients', ingredient));
        if (portion != null) {
          dependencies.add(('portions', portion));
          dependencies.add(('ingredientPortions', '${ingredient}_$portion'));
        }
      }
    }
    final documents = await Future.wait(
      dependencies.map((key) => reader.entity(key.$1, key.$2)),
    );
    documents.forEach(add);
    if ((await _capability()) != (sourceId, canEdit)) {
      throw StateError('The selected child mirror changed');
    }
    return (sourceId: sourceId, rows: rows.values.toList());
  });

  Future<({List<IngredientMirrorRow> items, bool canEdit})> quickFoods({
    Future<List<Map<String, Object?>>> Function(String source)? readSettings,
  }) => _read(() async {
    final (source, canEdit) = await _capability();
    final shortcuts = readSettings == null
        ? (await reader.shortcuts(limit: 12))
              .where(_live)
              .map((row) => Map<String, dynamic>.from(row['payload'] as Map))
              .toList()
        : source == null
        ? const <Map<String, dynamic>>[]
        : [
            for (final (index, item) in (await readSettings(source)).indexed)
              {
                'name': item['name'],
                'ingredient_id': item['ingredientId'],
                'portion_id': item['portionId'],
                'amount': item['amount'],
                'sort_order': index,
              },
          ];
    final foods = await Future.wait(
      shortcuts.map((shortcut) async {
        final ingredientId = shortcut['ingredient_id'];
        final quantity = shortcut['amount'];
        if (ingredientId is! int || quantity is! num || quantity <= 0) {
          return null;
        }
        final ingredient = await reader.entity('ingredients', ingredientId);
        if (!_live(ingredient)) return null;
        final payload = ingredient!['payload'] as Map;
        final portionId = shortcut['portion_id'];
        num? grams = payload['is_reference'] == 1 ? null : 1;
        if (portionId is int) {
          final link = await reader.entity(
            'ingredientPortions',
            '${ingredientId}_$portionId',
          );
          if (!_live(link)) return null;
          final portionGrams = (link!['payload'] as Map)['grams_per_portion'];
          if (portionGrams is! num || portionGrams <= 0) return null;
          grams = portionGrams;
        }
        final amount = portionId is int || grams == null ? quantity : 1;
        if (amount == 1 && portionId == null && grams != null) {
          grams = quantity;
        }
        return <String, dynamic>{
          'name': shortcut['name'],
          'order': shortcut['sort_order'],
          'amount': amount,
          'gramsPerUnit': grams,
          'ingredient': {'id': ingredient['id'], 'payload': payload},
          'ingredientMirrorId': ingredient['documentId'],
        };
      }),
    );
    final items = foods.whereType<IngredientMirrorRow>().toList()
      ..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));
    return (items: items, canEdit: canEdit);
  });

  Future<(String?, bool)> _capability() async {
    final metadata = await reader.metadata();
    return (
      metadata?['sourceId'] as String?,
      metadata?['quickTreatmentEditable'] == true,
    );
  }

  Future<T> _read<T>(Future<T> Function() operation) async {
    final initial = await _scope();
    final result = await operation();
    final verified = await _scope();
    if (initial != verified) {
      throw StateError('The selected child mirror changed');
    }
    return result;
  }

  Future<(String?, int?)> _scope() async {
    if (!isCurrent()) throw StateError('The selected child changed');
    final signal = await reader.signal(caregiverUid);
    if (!isCurrent() || signal?['ownerUid'] != childUid) {
      throw StateError('The selected child changed');
    }
    return (signal?['sourceId'] as String?, signal?['sequence'] as int?);
  }

  static bool _live(IngredientMirrorRow? row) =>
      row != null && row['deleted'] != true;

  static List<String> _words(String value) => ingredientSearchWords(value);
}
