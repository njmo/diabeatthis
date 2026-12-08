import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

import '../../domain/model/meal_status_flow.dart';
import 'firestore_family_entry_paths.dart';

/// Reads the child mirror directly. The per-account signal supplies the
/// mirror identity; Security Rules enforce membership on every entity query.
class FirestoreFamilyMirrorReader {
  const FirestoreFamilyMirrorReader(this.firestore, this.currentUid);

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  static const _server = GetOptions(source: Source.server);

  Future<Map<String, ({int records, int pending})>> readPublishedCounts({
    required String account,
    required Iterable<String> kinds,
    required bool Function() isCurrent,
    void Function(DocumentReference<Map<String, dynamic>>, int?)? observeGrant,
  }) async {
    void checkScope() {
      if (currentUid() != account || !isCurrent()) {
        throw StateError('Family mirror scope changed');
      }
    }

    checkScope();
    final familyId = await readFamilyEntryScope(firestore, account);
    final signal = familyMirrorSource(firestore, familyId);
    final scope = (await signal.get(_server)).data();
    final owner = scope?['ownerUid'];
    final source = scope?['sourceId'];
    if (owner is! String || source is! String) return {};
    final grant = familyPublicationGrant(firestore, familyId, source);
    final initialGrant = (await grant.get(_server)).data();
    final consent = initialGrant?['consentRevision'];
    checkScope();
    if (initialGrant?['enabled'] != true || consent is! int) {
      observeGrant?.call(grant, null);
      return {};
    }
    observeGrant?.call(grant, consent);

    const pageSize = 200;
    final result = <String, ({int records, int pending})>{};
    for (final kind in kinds) {
      checkScope();
      if (kind == 'stressEvents') {
        try {
          final stress = await firestore
              .doc('families/$familyId/mirror/stressConsent')
              .get(_server);
          if (stress.metadata.isFromCache ||
              stress.metadata.hasPendingWrites ||
              stress.data()?['ownerUid'] != owner ||
              stress.data()?['sourceId'] != source ||
              stress.data()?['consentRevision'] != consent ||
              stress.data()?['enabled'] != true)
            continue;
        } on FirebaseException catch (error) {
          if (error.code == 'permission-denied') continue;
          rethrow;
        }
      }
      final base = familyEntries(firestore, familyId, kind)
          .where('kind', isEqualTo: kind)
          .where('sourceId', isEqualTo: source)
          .where('consentRevision', isEqualTo: consent)
          .where('deleted', isEqualTo: false)
          .orderBy(FieldPath.documentId)
          .limit(pageSize);
      int total;
      try {
        total = (await base.count().get()).count ?? 0;
        // Do not fetch private stress payloads merely to count them.
        if (total == pageSize && kind != 'stressEvents') {
          total = 0;
          var next = base;
          while (true) {
            checkScope();
            final page = await next.get(_server);
            total += page.size;
            if (page.size < pageSize) break;
            next = base.startAfterDocument(page.docs.last);
          }
        }
      } on FirebaseException catch (error) {
        if (error.code == 'permission-denied' &&
            [
              'stressEvents',
              'mealWizardLinks',
              'mealAdvisorResults',
            ].contains(kind))
          continue;
        rethrow;
      }
      result[kind] = (records: total, pending: 0);
    }
    final latestScope = (await signal.get(_server)).data();
    final latestGrant = (await grant.get(_server)).data();
    checkScope();
    if (latestScope?['ownerUid'] != owner ||
        latestScope?['sourceId'] != source ||
        latestGrant?['enabled'] != true ||
        latestGrant?['consentRevision'] != consent) {
      return {};
    }
    if (result.containsKey('stressEvents')) {
      try {
        final category = await firestore
            .doc('families/$familyId/mirror/stressConsent')
            .get(_server);
        checkScope();
        if (category.metadata.isFromCache ||
            category.metadata.hasPendingWrites ||
            category.data()?['ownerUid'] != owner ||
            category.data()?['sourceId'] != source ||
            category.data()?['consentRevision'] != consent ||
            category.data()?['enabled'] != true) {
          result.remove('stressEvents');
        }
      } on FirebaseException catch (error) {
        if (error.code != 'permission-denied') rethrow;
        result.remove('stressEvents');
      }
    }
    return result;
  }

  Future<Map<String, dynamic>?> read({
    required String account,
    required Map<String, Object?>? view,
    required int after,
    required String? previousOwner,
    required String? previousSource,
    List<String>? entityKinds,
    void Function(Query<Map<String, dynamic>>)? observePublishedQuery,
    void Function(DocumentReference<Map<String, dynamic>>)? observeGrant,
  }) async {
    void checkAccount() {
      if (currentUid() != account) throw StateError('Family account changed');
    }

    Future<Map<String, dynamic>?> readScopeDocument(
      DocumentReference<Map<String, dynamic>> ref,
      String label,
    ) async {
      try {
        return (await ref.get(_server)).data();
      } on FirebaseException catch (error) {
        if (kDebugMode) {
          debugPrint('FamilyMirror: $label read failed (${error.code})');
        }
        rethrow;
      }
    }

    checkAccount();
    final familyId = await readFamilyEntryScope(firestore, account);
    final signal = familyMirrorSource(firestore, familyId);
    final scope = await readScopeDocument(signal, 'initial signal');
    checkAccount();
    final owner = scope?['ownerUid'];
    final source = scope?['sourceId'];
    final sequence = scope?['sequence'];
    if (owner is! String || source is! String || sequence is! int) return null;
    final kind = view?['view'];
    final grant = familyPublicationGrant(firestore, familyId, source);
    observeGrant?.call(grant);
    Future<int> activeConsent() async {
      final state = await readScopeDocument(grant, 'publication grant');
      final revision = state?['consentRevision'];
      if (state?['enabled'] != true || revision is! int || revision < 1) {
        throw StateError('Family publication consent unavailable');
      }
      return revision;
    }

    final consent = await activeConsent();
    final records = _MirrorRecords(
      (kind) => familyEntries(firestore, familyId, kind)
          .where('sourceId', isEqualTo: source)
          .where('consentRevision', isEqualTo: consent)
          .where('deleted', isEqualTo: false),
      observeQuery: observePublishedQuery,
    );

    Map<String, dynamic>? result;
    if (kind == 'home') {
      await records.home(
        view!['date'] as String,
        view['startMs'] as int,
        view['endMs'] as int,
      );
    } else if (kind == 'meal') {
      await records.meal(view!['mealId'] as int, view['context'] == true);
    } else if (kind == 'mealProgress') {
      await records.addMealRows('mealHistory', view!['mealId'] as int);
    } else if (kind == 'ingredient') {
      await records.ingredientDetails(view!['ingredientId'] as int);
    } else if (kind == 'ingredientCatalog') {
      // The catalog provider owns the ingredient queries and their cache.
      result = {'records': const <Object>[]};
    } else if (kind == 'mealPlanning') {
      // Read the meal version before reading its ingredients. A concurrent
      // ingredient change invalidates that version on the child's database.
      await records.readAllPublished('meals');
      await Future.wait([
        for (final collection in [
          'mealIngredients',
          'ingredients',
          'ingredientPortions',
          'portions',
          'ingredientOrigins',
        ])
          records.readAllPublished(collection),
      ]);
    } else if (kind == 'activityHistory') {
      await Future.wait([
        for (final activityKind in [
          'activityLogs',
          'activities',
          'activityOccurrences',
          'activityOccurrenceReschedules',
          'activitySchedules',
        ])
          records.readAllPublished(activityKind),
      ]);
    } else {
      result = {'records': const <Object>[], 'cursor': sequence};
    }

    if (await activeConsent() != consent) {
      throw StateError('Family publication consent changed');
    }
    final verified = await readScopeDocument(signal, 'verified signal');
    checkAccount();
    if (verified?['ownerUid'] != owner || verified?['sourceId'] != source) {
      throw StateError('Family mirror scope changed');
    }

    return {
      'ownerUid': owner,
      'sourceId': source,
      'sequence': sequence,
      ...?result,
      if (result == null) 'records': records.visible.values.toList(),
    };
  }
}

class _MirrorRecords {
  _MirrorRecords(this.published, {this.observeQuery});
  final Query<Map<String, dynamic>> Function(String kind) published;
  final void Function(Query<Map<String, dynamic>>)? observeQuery;
  final visible = <String, Map<String, dynamic>>{};
  static const _server = GetOptions(source: Source.server);

  Map<String, dynamic> decode(Map<String, dynamic> data, {String? mirrorId}) =>
      {
        'kind': data['kind'],
        'id': data['id'],
        'revision': data['revision'],
        if (mirrorId != null) 'mirrorId': mirrorId,
        if (data.containsKey('changeToken')) 'changeToken': data['changeToken'],
        if (data.containsKey('consentRevision'))
          'consentRevision': data['consentRevision'],
        'sequence': data['sequence'],
        'deleted': data['deleted'],
        'payload': data['payload'],
      };

  void add(Iterable<Map<String, dynamic>> rows) {
    for (final row in rows) {
      visible["${row['kind']}/${row['id']}"] = row;
    }
  }

  Future<Map<String, dynamic>?> readOne(String kind, int id) async {
    final records = await query(
      kind,
      (query) => query.where('id', isEqualTo: '$id'),
      limit: 1,
    );
    add(records);
    return records.firstOrNull;
  }

  Future<List<Map<String, dynamic>>> query(
    String kind,
    Query<Map<String, dynamic>> Function(Query<Map<String, dynamic>>) filter, {
    int limit = 200,
  }) async {
    final request = filter(
      published(kind).where('kind', isEqualTo: kind),
    ).limit(limit + 1);
    final QuerySnapshot<Map<String, dynamic>> snapshot;
    try {
      snapshot = await request.get(_server);
    } on FirebaseException catch (error) {
      if (kDebugMode) {
        debugPrint('FamilyMirror: $kind query failed (${error.code})');
      }
      rethrow;
    }
    observeQuery?.call(request);
    if (snapshot.size > limit && limit == 200) {
      throw StateError('Family view exceeds its record limit');
    }
    return snapshot.docs
        .take(limit)
        .where((doc) => doc.data()['deleted'] != true)
        .map((doc) => decode(doc.data(), mirrorId: doc.id))
        .toList();
  }

  Iterable<int> ids(Iterable<Map<String, dynamic>> rows, String field) => rows
      .map((row) => (row['payload'] as Map)[field])
      .whereType<int>()
      .toSet();

  Future<void> readAllPublished(String kind) async {
    const pageSize = 100;
    final base = published(kind)
        .where('kind', isEqualTo: kind)
        .orderBy(FieldPath.documentId)
        .limit(pageSize);
    String? after;
    while (true) {
      final page = after == null ? base : base.startAfter([after]);
      final snapshot = await page.get(_server);
      observeQuery?.call(page);
      add(snapshot.docs.map((doc) => decode(doc.data(), mirrorId: doc.id)));
      if (snapshot.size < pageSize) return;
      after = snapshot.docs.last.id;
    }
  }

  Future<void> home(String day, int start, int end) async {
    Query<Map<String, dynamic>> dashboardMeals(
      Query<Map<String, dynamic>> query,
    ) => query.where('payload.purpose', isEqualTo: 'meal');
    Query<Map<String, dynamic>> plannedMeals(
      Query<Map<String, dynamic>> query,
    ) => dashboardMeals(query).where('payload.status', isEqualTo: 'planned');
    final groups = await Future.wait([
      query(
        'meals',
        (q) => plannedMeals(
          q,
        ).where('payload.planned_at', isGreaterThanOrEqualTo: start),
      ),
      query(
        'meals',
        (q) => plannedMeals(
          q,
        ).where('payload.planned_day', isGreaterThanOrEqualTo: day),
      ),
      query(
        'meals',
        (q) => dashboardMeals(q).where(
          'payload.status',
          whereIn: [
            ...mealStatusesBlockingAnotherMealActivation,
            ...mealStatusesReadyToSummarize,
          ],
        ),
      ),
    ]);
    add([
      ...[
        ...groups[0],
        ...groups[1],
      ].where((row) => (row['payload'] as Map)['status'] == 'planned'),
      ...groups[2],
    ]);
    await Future.wait([
      activities(start, end, summarize: true),
      query(
        'workflowLocks',
        (q) => q.where('payload.active', isEqualTo: 1),
      ).then(add),
    ]);
  }

  Future<void> activities(int start, int end, {required bool summarize}) async {
    final groups = await Future.wait([
      query(
        'activityOccurrences',
        (q) => q.where(
          'payload.started_at',
          isGreaterThanOrEqualTo: start,
          isLessThan: end,
        ),
      ),
      query('activityLogs', (q) => q.where('payload.ended_at', isNull: true)),
      query(
        'activityLogs',
        (q) => q.where(
          'payload.ended_at',
          isGreaterThanOrEqualTo: start,
          isLessThan: end,
        ),
      ),
    ]);
    final upcoming = groups[0].where(
      (row) =>
          ['pending', 'planned'].contains((row['payload'] as Map)['status']),
    );
    final logs = [
      ...groups[1],
      ...groups[2].where((row) {
        final payload = row['payload'] as Map;
        return !summarize ||
            payload['summarized_at'] == null &&
                payload['summary_dismissed_at'] == null;
      }),
    ];
    final all = [...upcoming, ...logs];
    add(all);
    await Future.wait([
      for (final id in ids(all, 'activity_id')) readOne('activities', id),
      for (final id in ids(upcoming, 'activity_log_id'))
        readOne('activityLogs', id),
      for (final id in ids(upcoming, 'id'))
        readOne('activityOccurrenceReschedules', id),
      if (summarize)
        for (final id in ids(logs, 'id'))
          query(
            'activityOccurrences',
            (q) => q.where('payload.activity_log_id', isEqualTo: id),
          ).then(add),
    ]);
  }

  Future<List<Map<String, dynamic>>> addMealRows(String kind, int id) async {
    final rows = await query(
      kind,
      (q) => q.where('payload.meal_id', isEqualTo: id),
    );
    add(rows);
    return rows;
  }

  Future<void> _optionalHistory(Future<Object?> Function() read) async {
    try {
      await read();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
    }
  }

  Future<void> meal(int id, bool context) async {
    final meal = await readOne('meals', id);
    if (meal == null) throw StateError('Meal unavailable');
    final parts = await Future.wait([
      addMealRows('mealIngredients', id),
      addMealRows('mealSnapshots', id),
      addMealRows('mealHistory', id),
    ]);
    if (!context) {
      await Future.wait([
        _optionalHistory(() => addMealRows('mealWizardLinks', id)),
        _optionalHistory(() => readOne('mealAdvisorResults', id)),
      ]);
    }
    final mealPayload = meal['payload'] as Map;
    final items = parts[0];
    final snapshots = parts[1].map((row) => row['payload'] as Map);
    final planned = snapshots
        .where((row) => row['snapshot_type'] == 'planned')
        .firstOrNull;
    final consumed = snapshots
        .where((row) => row['snapshot_type'] == 'consumed')
        .firstOrNull;
    await Future.wait([
      for (final ingredientId in ids(items, 'ingredient_id'))
        ingredient(
          ingredientId,
          [
            planned?['calculated_at'] ??
                planned?['created_at'] ??
                mealPayload['created_at'],
            for (final item in items.where(
              (row) => (row['payload'] as Map)['ingredient_id'] == ingredientId,
            ))
              consumed?['calculated_at'] ??
                  consumed?['created_at'] ??
                  (item['payload'] as Map)['created_at'],
          ].whereType<int>().toSet(),
        ),
      for (final id in ids(items, 'portion_id')) readOne('portions', id),
      if (context) ...[
        query(
          'meals',
          (q) => q
              .where('payload.name', isEqualTo: mealPayload['name'])
              .where(
                'payload.status',
                whereIn: [
                  'eaten',
                  'eaten-extra',
                  'eaten-bolused',
                  'summarized',
                ],
              )
              .orderBy('payload.created_at', descending: true),
          limit: 6,
        ).then(
          (rows) => add(rows.where((row) => row['id'] != meal['id']).take(5)),
        ),
        activities(
          DateTime.now()
              .subtract(const Duration(hours: 3))
              .millisecondsSinceEpoch,
          DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch +
              1,
          summarize: false,
        ),
      ],
    ]);
  }

  Future<void> ingredientDetails(int id) async {
    Query<Map<String, dynamic>> byIngredient(
      Query<Map<String, dynamic>> query,
    ) => query.where('payload.ingredient_id', isEqualTo: id);
    await Future.wait([
      ingredient(id, const <int>{}),
      query('ingredientOrigins', byIngredient).then(add),
      query('mealIngredients', byIngredient).then((links) async {
        add(links);
        await Future.wait([
          for (final mealId in ids(links, 'meal_id')) readOne('meals', mealId),
        ]);
      }),
      query('ingredientPortions', byIngredient).then((links) async {
        add(links);
        await Future.wait([
          for (final portionId in ids(links, 'portion_id'))
            readOne('portions', portionId),
        ]);
      }),
    ]);
  }

  Future<void> ingredient(int id, Set<int> times) async {
    if (await readOne('ingredients', id) == null) {
      throw StateError('Ingredient unavailable');
    }
    Query<Map<String, dynamic>> base(Query<Map<String, dynamic>> query) =>
        query.where('payload.ingredient_id', isEqualTo: id);
    if (times.isEmpty) {
      add(await query('ingredientHistory', base));
      return;
    }
    await Future.wait([
      for (final time in times)
        query(
          'ingredientHistory',
          (q) => base(q)
              .where('payload.created_at', isGreaterThan: time)
              .orderBy('payload.created_at'),
          limit: 1,
        ).then(add),
    ]);
  }
}
