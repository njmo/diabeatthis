import 'package:drift/drift.dart' show Value;

import '../../core/domain/model/meal.dart' as domain;
import '../../core/drift/database_impl.dart';
import '../../core/drift/mappers/meal_drift_mapper.dart';
import 'meal_write_port.dart';

final class DriftMealWritePort implements MealWritePort, MealHistoryWritePort {
  const DriftMealWritePort(this._db);

  final DatabaseImpl _db;

  @override
  Future<T> transaction<T>(Future<T> Function() action) =>
      _db.transaction(action);

  @override
  Future<domain.Meal> create(MealCreation draft) async {
    final row = await _db
        .into(_db.meal)
        .insertReturning(
          MealCompanion.insert(
            name: draft.purpose == domain.MealPurpose.lowTreatment
                ? ''
                : draft.name,
            category: Value(draft.category?.name),
            plannedAt: Value(draft.plannedAt?.millisecondsSinceEpoch),
            plannedDay: Value(draft.plannedDay),
            purpose: Value(draft.purpose.storageValue),
            status: Value(draft.status),
            notes: Value(draft.notes),
            mealTemplateId: Value(draft.mealTemplateId),
            basedOnMealId: Value(draft.basedOnMealId),
          ),
        );
    return row.toDomain();
  }

  @override
  Future<int> update(int id, MealUpdate changes) => _db.mealDao.writeMeal(
    id,
    MealCompanion(
      name: Value.absentIfNull(changes.name),
      category: _field(changes.category, (category) => category?.name),
      plannedAt: _field(
        changes.plannedAt,
        (time) => time?.millisecondsSinceEpoch,
      ),
      plannedDay: _field(changes.plannedDay, (day) => day),
      notes: _field(changes.notes, (notes) => notes),
      createdAt: Value.absentIfNull(changes.createdAt?.millisecondsSinceEpoch),
    ),
  );

  @override
  Future<void> delete(int id) => _db.mealDao.deleteMealAndGeneratedData(id);

  @override
  Future<bool> tryUpdateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  }) => _db.mealDao.tryUpdateMealStatus(id, status, occurredAt: occurredAt);

  @override
  Future<bool> interruptMeal(int id, {String? expectedStatus}) =>
      _db.mealDao.interruptMeal(id, expectedStatus: expectedStatus);

  @override
  Future<bool> summarizeConfirmedMealAfterBolus(int mealId) =>
      _db.mealDao.summarizeConfirmedMealAfterBolus(mealId);

  @override
  Future<void> updateMealStatus(
    int id,
    String status, {
    DateTime? occurredAt,
  }) => _db.mealDao.updateMealStatus(id, status, occurredAt: occurredAt);

  @override
  Future<void> correctHistoryTime(MealHistoryEntry entry) =>
      _db.mealDao.updateMealStatusHistoryTime(
        entry.mealId,
        entry.status,
        entry.occurredAt,
      );

  @override
  Future<void> clearInterruptedEatingHistory(int mealId) =>
      _db.mealDao.clearInterruptedEatingHistory(mealId);
}

Value<T> _field<S, T>(MealField<S>? field, T Function(S) convert) =>
    field == null ? const Value.absent() : Value(convert(field.value));
