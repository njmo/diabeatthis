import 'package:drift/drift.dart';

import '../../../common/ingredient_catalog/ingredient_search_normalizer.dart';
import '../../../common/ingredient_catalog/rank_local_ingredients.dart';
import '../../../common/meal/recorded_meal_conversion_unavailable.dart';
import '../../domain/model/meal_macro_summary.dart';
import '../database_impl.dart';

part 'ingredient_dao.g.dart';

@DriftAccessor(include: {'../schemas/tables/ingredient.drift'})
class IngredientDao extends DatabaseAccessor<DatabaseImpl>
    with _$IngredientDaoMixin {
  IngredientDao(super.db);

  Future<List<IngredientData>> getIngredientsInMeal(int mealId) {
    final query =
        select(db.ingredient).join([
            innerJoin(
              db.mealIngredients,
              db.mealIngredients.ingredientId.equalsExp(db.ingredient.id),
            ),
          ])
          ..where(db.mealIngredients.mealId.equals(mealId))
          ..orderBy([OrderingTerm.asc(db.mealIngredients.id)]);

    return query.map((row) => row.readTable(db.ingredient)).get();
  }

  Future<IngredientData?> add(IngredientCompanion values) =>
      transaction(() async {
        final row = await into(ingredient).insertReturningOrNull(values);
        if (row != null) await insertLocalOrigin(row.id);
        return row;
      });

  Future<void> insertLocalOrigin(int id) => into(db.ingredientOrigin).insert(
    IngredientOriginCompanion.insert(
      ingredientId: Value(id),
      source: 'local',
      sourceId: id.toString(),
    ),
    mode: InsertMode.insertOrIgnore,
  );

  Future<int> finalizeOrigin(int id, IngredientOriginCompanion changes) =>
      (update(db.ingredientOrigin)..where(
            (row) =>
                row.ingredientId.equals(id) & row.creationMethod.equals('user'),
          ))
          .write(changes);

  Future<void> setIconIfMissing(
    int id,
    String name,
    String? brand,
    String path,
  ) => transaction(() async {
    final row =
        await (select(ingredient)..where(
              (row) =>
                  row.id.equals(id) &
                  row.name.equals(name) &
                  row.iconAssetPath.isNull() &
                  (brand == null
                      ? row.brand.isNull()
                      : row.brand.equals(brand)),
            ))
            .getSingleOrNull();
    if (row != null) {
      await writeIngredient(
        id,
        IngredientCompanion(iconAssetPath: Value(path)),
      );
    }
  });

  Future<IngredientData> getIngredientById(int id) {
    final query = select(db.ingredient)..where((tbl) => tbl.id.equals(id));

    return query.getSingle();
  }

  Stream<List<IngredientData>> watchIngredients({int? limit}) {
    final query = select(db.ingredient)
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.name)]);
    if (limit != null) {
      query.limit(limit);
    }

    return query.watch();
  }

  Stream<List<IngredientData>> watchIngredientsByQuery({
    required String queryString,
    required int limit,
  }) {
    if (limit <= 0) return Stream.value(const []);
    final terms = ingredientSearchWords(queryString);
    if (terms.isEmpty) return (_orderedIngredients()..limit(limit)).watch();
    return _ingredientSearchCandidates(terms).watch().asyncMap(
      (candidates) => _readRankedIngredients(candidates, queryString, limit),
    );
  }

  Future<List<IngredientData>> searchIngredientsByQuery({
    required String queryString,
    required int limit,
  }) async {
    if (limit <= 0) return [];
    final terms = ingredientSearchWords(queryString);
    if (terms.isEmpty) return (_orderedIngredients()..limit(limit)).get();
    return transaction(() async {
      final candidates = await _ingredientSearchCandidates(terms).get();
      return _readRankedIngredients(candidates, queryString, limit);
    });
  }

  SimpleSelectStatement<Ingredient, IngredientData> _orderedIngredients() =>
      select(db.ingredient)..orderBy([
        (row) => OrderingTerm.asc(row.name),
        (row) => OrderingTerm.asc(row.id),
      ]);

  Selectable<QueryRow> _ingredientSearchCandidates(List<String> terms) {
    // Let SQLite eliminate nonmatches before transferring rows. Keep other
    // Unicode text for the full Dart normalizer to handle.
    final prefilter = terms.toSet().take(8);
    final containsTerms = List.filled(
      prefilter.length,
      'instr(search_text, ?) > 0',
    ).join(' AND ');
    return customSelect(
      '''
SELECT id, name, brand
FROM (
  SELECT id, name, brand, $_ingredientSearchSqlText AS search_text
  FROM ingredient
)
WHERE length(CAST(search_text AS BLOB)) != length(search_text)
   OR ($containsTerms)
ORDER BY name, id
''',
      variables: prefilter.map(Variable.withString).toList(),
      readsFrom: {db.ingredient},
    );
  }

  Future<List<IngredientData>> _readRankedIngredients(
    List<QueryRow> candidates,
    String query,
    int limit,
  ) async {
    final ids = rankLocalIngredients(
      candidates,
      query,
      name: (row) => row.read<String>('name'),
      brand: (row) => row.readNullable<String>('brand'),
      limit: limit,
    ).map((row) => row.read<int>('id'));
    if (ids.isEmpty) return [];
    final rows = await (select(
      db.ingredient,
    )..where((row) => row.id.isIn(ids))).get();
    final byId = {for (final row in rows) row.id: row};
    return [
      for (final id in ids)
        if (byId[id] case final row?) row,
    ];
  }

  Future<List<IngredientData>> getLatestIngredients({int limit = 10}) {
    final query = select(db.ingredient)
      ..orderBy([
        (tbl) =>
            OrderingTerm(expression: tbl.createdAt, mode: OrderingMode.desc),
      ])
      ..limit(limit);

    return query.get();
  }

  Future<List<IngredientData>> searchIngredientsByNamesOrBrand({
    required List<String> names,
    required String? brand,
    required int limit,
  }) {
    final normalizedNames = names
        .map(_normalizeSearchTerm)
        .where((name) => name.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final normalizedBrand = _normalizeSearchTerm(brand ?? '');

    if (normalizedNames.isEmpty && normalizedBrand.isEmpty) {
      return Future.value(const []);
    }

    final query = select(db.ingredient)
      ..where((tbl) {
        Expression<bool>? condition;

        void addCondition(Expression<bool> expression) {
          condition = condition == null ? expression : condition! | expression;
        }

        for (final name in normalizedNames) {
          addCondition(tbl.name.like('%$name%'));
        }

        if (normalizedBrand.isNotEmpty) {
          addCondition(tbl.brand.like('%$normalizedBrand%'));
        }

        return condition ?? const Constant(false);
      })
      ..orderBy([(tbl) => OrderingTerm.asc(tbl.name)])
      ..limit(limit);

    return query.get();
  }

  Future<List<IngredientStatusHistoryData>> getIngredientStatusHistory(
    int ingredientId,
  ) {
    final query = select(ingredientStatusHistory)
      ..where((tbl) => tbl.ingredientId.equals(ingredientId))
      ..orderBy([
        (tbl) => OrderingTerm.desc(tbl.createdAt),
        (tbl) => OrderingTerm.desc(tbl.id),
      ]);

    return query.get();
  }

  Future<void> updateIngredientDetails({
    required int ingredientId,
    required String name,
    required double carbsPer100g,
    required double fatPer100g,
    required double fiberPer100g,
    required double proteinPer100g,
    required double nutritionConfidence,
    required bool isReference,
    required String? brand,
    required String? barcode,
  }) async {
    final count = await writeIngredient(
      ingredientId,
      IngredientCompanion(
        name: Value(name),
        carbsPer100g: Value(carbsPer100g),
        fatPer100g: Value(fatPer100g),
        fiberPer100g: Value(fiberPer100g),
        proteinPer100g: Value(proteinPer100g),
        nutritionConfidence: Value(nutritionConfidence),
        isReference: Value(isReference ? 1 : 0),
        brand: Value(brand),
        barcode: Value(barcode),
      ),
    );
    if (count == 0) throw StateError('Ingredient $ingredientId was not found');
  }

  Future<int> writeIngredient(int id, IngredientCompanion changes) =>
      transaction(() async {
        final current = await (select(
          ingredient,
        )..where((row) => row.id.equals(id))).getSingleOrNull();
        if (current == null) return 0;
        await _validateCatalogEdit(id, current, changes);
        final count =
            await (update(ingredient)..where((row) => row.id.equals(id))).write(
              changes.copyWith(
                updatedAt:
                    changes.updatedAt.present &&
                        changes.updatedAt.value != current.updatedAt
                    ? changes.updatedAt
                    : Value(
                        (DateTime.now().millisecondsSinceEpoch ~/ 1000) * 1000,
                      ),
                isSynced: const Value(false),
              ),
            );
        bool changed(Value<double> value, double previous) =>
            value.present && value.value != previous;
        if (changed(changes.carbsPer100g, current.carbsPer100g) ||
            changed(changes.fatPer100g, current.fatPer100g) ||
            changed(changes.fiberPer100g, current.fiberPer100g) ||
            changed(changes.proteinPer100g, current.proteinPer100g) ||
            changed(changes.nutritionConfidence, current.nutritionConfidence)) {
          await into(ingredientStatusHistory).insert(
            IngredientStatusHistoryCompanion.insert(
              ingredientId: id,
              carbsPer100g: current.carbsPer100g,
              fatPer100g: current.fatPer100g,
              fiberPer100g: current.fiberPer100g,
              proteinPer100g: current.proteinPer100g,
              nutritionConfidence: current.nutritionConfidence,
            ),
          );
        }
        return count;
      });

  Future<void> _validateCatalogEdit(
    int id,
    IngredientData current,
    IngredientCompanion changes,
  ) async {
    bool changed<T>(Value<T> value, T previous) =>
        value.present && value.value != previous;
    if (!changed(changes.name, current.name) &&
        !changed(changes.iconAssetPath, current.iconAssetPath) &&
        !changed(changes.carbsPer100g, current.carbsPer100g) &&
        !changed(changes.fiberPer100g, current.fiberPer100g) &&
        !changed(changes.fatPer100g, current.fatPer100g) &&
        !changed(changes.proteinPer100g, current.proteinPer100g) &&
        !changed(changes.carbsLabelMode, current.carbsLabelMode) &&
        !changed(changes.brand, current.brand) &&
        !changed(changes.barcode, current.barcode) &&
        !changed(changes.isReference, current.isReference)) {
      return;
    }

    final origin = await (select(
      db.ingredientOrigin,
    )..where((row) => row.ingredientId.equals(id))).getSingleOrNull();
    if (origin?.source == 'firebase') {
      throw StateError(
        'Catalog facts are immutable; create a local copy to edit',
      );
    }
  }

  Future<void> updateIngredientBarcodeIfMissing({
    required int ingredientId,
    required String barcode,
  }) => transaction(() async {
    final row =
        await (select(ingredient)..where(
              (row) =>
                  row.id.equals(ingredientId) &
                  (row.barcode.isNull() | row.barcode.equals('')),
            ))
            .getSingleOrNull();
    if (row != null) {
      await writeIngredient(
        ingredientId,
        IngredientCompanion(barcode: Value(barcode)),
      );
    }
  });

  Future<void> _ensureRecordedPortionConversions(int mealId) async {
    final unknown = await customSelect(
      'SELECT mi.id FROM meal_ingredients mi JOIN ingredient i ON i.id = mi.ingredient_id '
      'WHERE mi.meal_id = ? AND mi.portion_id IS NOT NULL '
      'AND mi.grams_per_portion_used IS NULL AND i.is_reference = 0 LIMIT 1',
      variables: [Variable.withInt(mealId)],
      readsFrom: {db.mealIngredients, db.ingredient},
    ).getSingleOrNull();
    if (unknown != null) {
      throw RecordedMealConversionUnavailable();
    }
  }

  Future<MealMacroSummary?> totalsForMealConsumed(int mealId) async {
    await _ensureRecordedPortionConversions(mealId);
    final mi = db.mealIngredients;
    final ing = ingredient;
    final ip = db.ingredientPortions;

    final base = select(mi).join([
      innerJoin(ing, ing.id.equalsExp(mi.ingredientId)),
      leftOuterJoin(
        ip,
        ip.ingredientId.equalsExp(mi.ingredientId) &
            ip.portionId.equalsExp(mi.portionId),
      ),
    ])..where(mi.mealId.equals(mealId));

    final effectiveAmount = CaseWhenExpression<double>(
      cases: [
        CaseWhen(
          mi.entryType.equals('extra'),
          then: CaseWhenExpression<double>(
            cases: [
              CaseWhen(mi.consumedAmount.isNull(), then: const Constant(0.0)),
            ],
            orElse: mi.consumedAmount.cast<double>(),
          ),
        ),
      ],
      orElse: CaseWhenExpression<double>(
        cases: [
          CaseWhen(mi.consumedAmount.isNull(), then: mi.amount.cast<double>()),
        ],
        orElse: mi.consumedAmount.cast<double>(),
      ),
    );

    final grams = CaseWhenExpression<double>(
      cases: [
        CaseWhen(
          ing.isReference.equals(1),
          then: effectiveAmount * const Constant(100.0),
        ),
        CaseWhen(
          mi.gramsPerPortionUsed.isNotNull(),
          then: effectiveAmount * mi.gramsPerPortionUsed.cast<double>(),
        ),
        CaseWhen(mi.portionId.isNull(), then: effectiveAmount),
      ],
      orElse: effectiveAmount * ip.gramsPerPortion.cast<double>(),
    );

    final totalGrams = grams.sum();
    final carbsG = (grams * ing.carbsPer100g / const Constant(100.0)).sum();
    final fiberG = (grams * ing.fiberPer100g / const Constant(100.0)).sum();
    final netCarbsG = (grams * _netCarbsPer100g(ing) / const Constant(100.0))
        .sum();
    final proteinG = (grams * ing.proteinPer100g / const Constant(100.0)).sum();
    final fatG = (grams * ing.fatPer100g / const Constant(100.0)).sum();

    final q = base
      ..addColumns([
        mi.mealId,
        carbsG,
        fiberG,
        netCarbsG,
        proteinG,
        fatG,
        totalGrams,
      ])
      ..groupBy([mi.mealId]);

    final row = await q.getSingleOrNull();
    if (row == null) return null;

    return MealMacroSummary(
      carbsGrams: row.read(carbsG) ?? 0.0,
      fatGrams: row.read(fatG) ?? 0.0,
      proteinGrams: row.read(proteinG) ?? 0.0,
      fiberGrams: row.read(fiberG) ?? 0.0,
      totalGrams: row.read(totalGrams) ?? 0.0,
      netCarbsGrams: row.read(netCarbsG) ?? 0.0,
    );
  }

  Future<MealMacroSummary?> totalsForMeal(int mealId) async {
    await _ensureRecordedPortionConversions(mealId);
    final mi = db.mealIngredients;
    final ing = ingredient;
    final ip = db.ingredientPortions;

    final base = select(mi).join([
      innerJoin(ing, ing.id.equalsExp(mi.ingredientId)),
      leftOuterJoin(
        ip,
        ip.ingredientId.equalsExp(mi.ingredientId) &
            ip.portionId.equalsExp(mi.portionId),
      ),
    ])..where(mi.mealId.equals(mealId));

    final grams = CaseWhenExpression<double>(
      cases: [
        CaseWhen(
          ing.isReference.equals(1),
          then: mi.amount.cast<double>() * const Constant(100.0),
        ),
        CaseWhen(
          mi.gramsPerPortionUsed.isNotNull(),
          then:
              mi.amount.cast<double>() * mi.gramsPerPortionUsed.cast<double>(),
        ),
        CaseWhen(mi.portionId.isNull(), then: mi.amount.cast<double>()),
      ],
      orElse: mi.amount.cast<double>() * ip.gramsPerPortion.cast<double>(),
    );

    final totalGrams = grams.sum();
    final carbsG = (grams * ing.carbsPer100g / const Constant(100.0)).sum();
    final fiberG = (grams * ing.fiberPer100g / const Constant(100.0)).sum();
    final netCarbsG = (grams * _netCarbsPer100g(ing) / const Constant(100.0))
        .sum();
    final proteinG = (grams * ing.proteinPer100g / const Constant(100.0)).sum();
    final fatG = (grams * ing.fatPer100g / const Constant(100.0)).sum();

    final q = base
      ..addColumns([
        mi.mealId,
        carbsG,
        fiberG,
        netCarbsG,
        proteinG,
        fatG,
        totalGrams,
      ])
      ..groupBy([mi.mealId]);

    final row = await q.getSingleOrNull();
    if (row == null) return null;

    return MealMacroSummary(
      carbsGrams: row.read(carbsG) ?? 0.0,
      fatGrams: row.read(fatG) ?? 0.0,
      proteinGrams: row.read(proteinG) ?? 0.0,
      fiberGrams: row.read(fiberG) ?? 0.0,
      totalGrams: row.read(totalGrams) ?? 0.0,
      netCarbsGrams: row.read(netCarbsG) ?? 0.0,
    );
  }
}

Expression<double> _netCarbsPer100g(Ingredient ing) {
  final nonEuNetCarbs = ing.carbsPer100g - ing.fiberPer100g;
  return CaseWhenExpression<double>(
    cases: [
      CaseWhen(
        ing.carbsLabelMode.equals('non_eu') &
            nonEuNetCarbs.isBiggerThanValue(0),
        then: nonEuNetCarbs,
      ),
      CaseWhen(ing.carbsLabelMode.equals('non_eu'), then: const Constant(0.0)),
    ],
    orElse: ing.carbsPer100g,
  );
}

String _normalizeSearchTerm(String value) => value.trim().toLowerCase();

final _ingredientSearchSqlText = 'ĄĆĘŁŃÓŚŹŻąćęłńóśźż'
    .split('')
    .fold(
      "lower(name || ' ' || coalesce(brand, ''))",
      (expression, letter) =>
          "replace($expression, '$letter', '${ingredientSearchWords(letter).single}')",
    );
