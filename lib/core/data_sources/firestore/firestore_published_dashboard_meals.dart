import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/model/meal.dart';
import '../../domain/model/meal_status_flow.dart';
import 'decode_family_mirror_meal.dart';
import 'firestore_family_entry_paths.dart';

class FirestorePublishedDashboardMeals {
  const FirestorePublishedDashboardMeals(
    this.firestore, {
    required this.child,
    required this.memberUid,
    required this.source,
    required this.isCurrent,
  });

  final FirebaseFirestore firestore;
  final String child;
  final String memberUid;
  final String source;
  final bool Function() isCurrent;

  Stream<List<Meal>> watch(DateTime day) async* {
    final familyId = await readFamilyEntryScope(
      firestore,
      memberUid,
    ).timeout(const Duration(seconds: 10));
    if (isCurrent()) yield* _watch(day, familyId);
  }

  Stream<List<Meal>> _watch(DateTime day, String familyId) => Stream.multi((
    output,
  ) {
    final localDay = day.toLocal();
    final start = DateTime(localDay.year, localDay.month, localDay.day);
    final dayKey = start.toIso8601String().split('T').first;
    final pages = <StreamSubscription<List<Meal>>>[];
    var revision = 0;
    var generation = 0;
    final initialWait = Timer(const Duration(seconds: 10), () {
      if (isCurrent()) {
        output.addError(TimeoutException('Waiting for dashboard meals'));
      }
    });

    void stopPages() {
      generation++;
      for (final page in pages) {
        unawaited(page.cancel());
      }
      pages.clear();
    }

    void startPages(int nextRevision) {
      stopPages();
      final run = generation;
      final base = familyEntries(firestore, familyId, 'meals')
          .where('kind', isEqualTo: 'meals')
          .where('sourceId', isEqualTo: source)
          .where('consentRevision', isEqualTo: nextRevision)
          .where('deleted', isEqualTo: false)
          .where('payload.purpose', isEqualTo: 'meal');
      final planned = base.where('payload.status', isEqualTo: 'planned');
      final queries = [
        planned.where(
          'payload.planned_at',
          isGreaterThanOrEqualTo: start.millisecondsSinceEpoch,
        ),
        planned.where('payload.planned_day', isGreaterThanOrEqualTo: dayKey),
        base.where(
          'payload.status',
          whereIn: [
            ...mealStatusesBlockingAnotherMealActivation,
            ...mealStatusesReadyToSummarize,
          ],
        ),
      ];
      final values = List<List<Meal>?>.filled(queries.length, null);
      for (var i = 0; i < queries.length; i++) {
        final index = i;
        pages.add(
          _watchPages(queries[i], switch (i) {
            0 => 'payload.planned_at',
            1 => 'payload.planned_day',
            _ => null,
          }).listen(
            (meals) {
              if (generation != run || !isCurrent()) return;
              values[index] = meals;
              if (values.any((value) => value == null)) return;
              initialWait.cancel();
              output.add(
                {
                  for (final page in values)
                    for (final meal in page!) meal.id: meal,
                }.values.toList(),
              );
            },
            onError: (Object error, StackTrace stack) {
              if (generation == run && isCurrent()) {
                initialWait.cancel();
                values[index] = null;
                output.addError(error, stack);
              }
            },
          ),
        );
      }
    }

    final grant = familyPublicationGrant(firestore, familyId, source)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (!isCurrent()) {
              initialWait.cancel();
              stopPages();
              output.close();
              return;
            }
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              return;
            }
            final data = snapshot.data();
            final next = data?['consentRevision'];
            if (data?['enabled'] != true || next is! int || next < 1) {
              initialWait.cancel();
              revision = 0;
              stopPages();
              output.add(const []);
            } else if (next != revision) {
              if (revision != 0) output.add(const []);
              revision = next;
              startPages(next);
            }
          },
          onError: (Object error, StackTrace stack) {
            initialWait.cancel();
            stopPages();
            output.addError(error, stack);
          },
        );
    output.onCancel = () async {
      initialWait.cancel();
      stopPages();
      await grant.cancel();
    };
  });

  Stream<List<Meal>> _watchPages(
    Query<Map<String, dynamic>> query,
    String? sortField, [
    QueryDocumentSnapshot<Map<String, dynamic>>? after,
  ]) => Stream.multi((output) {
    const pageSize = 200;
    final page = (after == null ? query : query.startAfterDocument(after))
        .limit(pageSize);
    StreamSubscription<List<Meal>>? tail;
    ({String id, Object? sort})? boundary;
    var tailVersion = 0;
    List<Meal>? head;
    List<Meal>? rest;

    final subscription = page.snapshots(includeMetadataChanges: true).listen((
      snapshot,
    ) {
      if (!isCurrent() ||
          snapshot.metadata.isFromCache ||
          snapshot.metadata.hasPendingWrites) {
        return;
      }
      try {
        head = [
          for (final row in snapshot.docs)
            decodeFamilyMirrorMeal(row.data()['payload'] as Map),
        ];
      } catch (error, stack) {
        head = null;
        output.addError(error, stack);
        return;
      }
      final last = snapshot.size == pageSize ? snapshot.docs.last : null;
      final nextBoundary = last == null
          ? null
          : (id: last.id, sort: sortField == null ? null : last.get(sortField));
      if (boundary != nextBoundary) {
        boundary = nextBoundary;
        final version = ++tailVersion;
        unawaited(tail?.cancel());
        tail = null;
        rest = null;
        if (last != null) {
          tail = _watchPages(query, sortField, last).listen(
            (meals) {
              if (version != tailVersion) return;
              rest = meals;
              if (head case final current?) output.add([...current, ...meals]);
            },
            onError: (Object error, StackTrace stack) {
              if (version == tailVersion) {
                rest = null;
                output.addError(error, stack);
              }
            },
          );
        }
      }
      if (head case final current?) {
        if (last == null) {
          output.add(current);
        } else if (rest case final remaining?) {
          output.add([...current, ...remaining]);
        }
      }
    }, onError: output.addError);
    output.onCancel = () async {
      tailVersion++;
      await Future.wait([
        subscription.cancel(),
        if (tail != null) tail!.cancel(),
      ]);
    };
  });
}
