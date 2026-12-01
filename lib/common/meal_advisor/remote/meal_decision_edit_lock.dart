import 'package:clock/clock.dart';
import 'package:drift/drift.dart';

import '../../../core/drift/database_impl.dart';

const mealDecisionAcceptanceGrace = Duration(minutes: 5);

class MealDecisionRequiresSyncedMeal implements Exception {
  const MealDecisionRequiresSyncedMeal();
}

/// The transport definitively rejected creation without committing a request.
class MealDecisionCreationRejected implements Exception {
  const MealDecisionCreationRejected(this.reason);

  final Object reason;
}

class MealDecisionEditLock {
  const MealDecisionEditLock(this.db);

  final DatabaseImpl db;

  Future<void> install() async {
    await db.customStatement('''
    CREATE TABLE IF NOT EXISTS meal_decision_edit_lock (
      request_id TEXT PRIMARY KEY,
      meal_id INTEGER NOT NULL REFERENCES meal(id) ON DELETE CASCADE,
      deadline INTEGER
    )
  ''');
    await db.customStatement(
      'UPDATE meal_decision_edit_lock SET deadline = ? WHERE deadline IS NULL',
      [clock.now().add(mealDecisionAcceptanceGrace).millisecondsSinceEpoch],
    );
    // Guard the table so direct edits, import and foreign-key actions follow
    // the same rule. Consumption and technical writes after start can continue.
    const changedFields = [
      'meal_id',
      'ingredient_id',
      'portion_id',
      'grams_per_portion_used',
      'amount',
      'quantity_confidence',
      'nutrition_confidence_override',
      'entry_type',
      'consumed_amount',
      'consumed_confidence',
      'prep_method',
      'notes',
    ];
    const activeLock = '''
      SELECT 1 FROM meal_decision_edit_lock AS lock
      JOIN meal ON meal.id = lock.meal_id
      WHERE meal.status = 'planned' AND (lock.deadline IS NULL OR
        lock.deadline > CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER))
    ''';
    for (final (event, predicate) in [
      ('INSERT', 'EXISTS ($activeLock AND lock.meal_id = NEW.meal_id)'),
      (
        'UPDATE',
        '(${changedFields.map((field) => 'OLD.$field IS NOT NEW.$field').join(' OR ')}) '
            'AND EXISTS ($activeLock AND lock.meal_id IN (OLD.meal_id, NEW.meal_id))',
      ),
      ('DELETE', 'EXISTS ($activeLock AND lock.meal_id = OLD.meal_id)'),
    ]) {
      await db.customStatement('''
        CREATE TRIGGER IF NOT EXISTS meal_decision_ingredients_${event.toLowerCase()}
        BEFORE $event ON meal_ingredients WHEN $predicate BEGIN
          SELECT RAISE(ABORT, 'Meal is awaiting a caregiver decision');
        END
      ''');
    }
  }

  Future<bool> hasPendingRequest(int mealId) async {
    final lock = await db
        .customSelect(
          'SELECT 1 FROM meal_decision_edit_lock '
          'WHERE meal_id = ? AND (deadline IS NULL OR deadline > ?) LIMIT 1',
          variables: [
            Variable(mealId),
            Variable(clock.now().millisecondsSinceEpoch),
          ],
        )
        .getSingleOrNull();
    return lock != null;
  }

  Future<void> requireEditable(int mealId) async {
    if (await hasPendingRequest(mealId)) {
      throw StateError('Meal is awaiting a caregiver decision');
    }
  }

  Future<Map<String, dynamic>> create(
    int mealId,
    String requestId,
    Future<Map<String, dynamic>> Function() send, {
    Future<bool> Function()? isMealConfirmed,
    Future<Map<String, dynamic>> Function()? reconcile,
  }) async {
    // The eligibility check and reservation share a transaction with local
    // writers. Keep the reservation if the transport result is ambiguous.
    final reserved = await db.transaction(() async {
      if (isMealConfirmed != null && !await isMealConfirmed()) {
        throw const MealDecisionRequiresSyncedMeal();
      }
      await db.customStatement(
        'INSERT OR IGNORE INTO meal_decision_edit_lock(request_id, meal_id, deadline) VALUES (?, ?, ?)',
        [
          requestId,
          mealId,
          clock.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
        ],
      );
      return (await db.customSelect('SELECT changes() AS count').getSingle())
              .read<int>('count') ==
          1;
    });
    final Map<String, dynamic> result;
    try {
      result = await (!reserved && reconcile != null ? reconcile() : send());
    } on MealDecisionCreationRejected {
      // A failure on a retry cannot disprove an earlier ambiguous commit.
      if (reserved) await _remove(requestId);
      rethrow;
    }
    await db.transaction(() async {
      await observe(mealId, result);
      if (result['requestId'] != requestId) await _remove(requestId);
    });
    return result;
  }

  Future<void> observe(
    int mealId,
    Map<String, dynamic> request, {
    bool existingOnly = false,
  }) async {
    final id = request['requestId'] ?? request['id'];
    if (id is! String) return;
    final status = request['status'];
    if (status == 'expired' ||
        status == 'accepted' ||
        status == 'acknowledged') {
      await _remove(id);
      return;
    }
    final deadline = request['deadline'];
    if (deadline is! int) return;
    final until = status == 'accepting' || request['acceptanceToken'] != null
        ? deadline + mealDecisionAcceptanceGrace.inMilliseconds
        : deadline;
    if (existingOnly) {
      await db.customStatement(
        'UPDATE meal_decision_edit_lock SET deadline = ? WHERE request_id = ? AND meal_id = ?',
        [until, id, mealId],
      );
      return;
    }
    await db.customStatement(
      'INSERT INTO meal_decision_edit_lock(request_id, meal_id, deadline) SELECT ?, id, ? FROM meal WHERE id = ? '
      'ON CONFLICT(request_id) DO UPDATE SET deadline = excluded.deadline',
      [id, until, mealId],
    );
  }

  Future<void> _remove(String id) => db.customStatement(
    'DELETE FROM meal_decision_edit_lock WHERE request_id = ?',
    [id],
  );
}
