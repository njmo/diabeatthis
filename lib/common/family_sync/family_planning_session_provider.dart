import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/data_sources/firestore/firestore_family_meal_history.dart';
import '../../core/data_sources/firestore/firestore_family_mirror_reader.dart';
import '../../core/drift/providers/database_provider.dart';
import '../meal_advisor/meal_decision_timing.dart';
import 'family_plan_submission_store.dart';
import 'family_planning_controller.dart';
import 'remote_database_provider.dart';

typedef FamilyPlanningSession = ({
  String? uid,
  bool home,
  int? mealId,
  bool context,
});

/// Each view owns its completeness and watermark. A partial snapshot never
/// advances the cursor of the full mirror used by planning editors.
final familyPlanningSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, FamilyPlanningSession>(
      (ref, session) => _createSession(ref, session),
    );

final familyDecisionMealSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, ({String? uid, int? mealId})>(
      (ref, target) => _createSession(ref, (
        uid: target.uid,
        home: false,
        mealId: target.mealId,
        context: true,
      )),
    );

final familyMealHistorySessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, String?>((ref, uid) {
      return _createSession(ref, (
        uid: uid,
        home: false,
        mealId: null,
        context: false,
      ), mealHistory: true);
    });

final familyIngredientDetailSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, ({String? uid, int ingredientId})>(
      (ref, target) => _createSession(ref, (
        uid: target.uid,
        home: false,
        mealId: null,
        context: false,
      ), ingredientId: target.ingredientId),
    );

final familyActivityHistorySessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, String?>((ref, uid) {
      return _createSession(ref, (
        uid: uid,
        home: false,
        mealId: null,
        context: false,
      ), activityHistory: true);
    });

final familyMealCreationSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, String?>((ref, uid) {
      return _createSession(ref, (
        uid: uid,
        home: false,
        mealId: null,
        context: false,
      ), mealCreation: true);
    });

final familyIngredientCatalogSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, String?>((ref, uid) {
      return _createSession(ref, (
        uid: uid,
        home: false,
        mealId: null,
        context: false,
      ), ingredientCatalog: true);
    });

final familyMealProgressSessionProvider = Provider.autoDispose
    .family<FamilyPlanningController, ({String uid, int mealId})>((ref, key) {
      return _createSession(ref, (
        uid: key.uid,
        home: false,
        mealId: key.mealId,
        context: false,
      ), mealProgress: true);
    });

FamilyPlanningController _createSession(
  Ref ref,
  FamilyPlanningSession session, {
  bool mealHistory = false,
  bool mealProgress = false,
  bool activityHistory = false,
  bool mealCreation = false,
  bool ingredientCatalog = false,
  int? ingredientId,
}) {
  final (:uid, :home, :mealId, :context) = session;
  final config = ref.watch(remoteDatabaseConfigProvider);
  final remote = ref.watch(remoteDatabaseProvider(config));
  final firestore = remote?.firestore;
  String? currentUid() {
    if (uid == null) return null;
    final current = remote?.currentUid();
    return current == uid ? current : null;
  }

  final typed = remote?.canPublish == true;
  final reader = typed && firestore != null
      ? FirestoreFamilyMirrorReader(firestore, currentUid)
      : null;
  final mealHistoryReader = typed && mealHistory && firestore != null
      ? FirestoreFamilyMealHistory(firestore, currentUid)
      : null;
  final detailQueries =
      <
        Query<Map<String, dynamic>>,
        StreamSubscription<QuerySnapshot<Map<String, dynamic>>>
      >{};
  DocumentReference<Map<String, dynamic>>? observedGrant;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? grantSubscription;
  Timer? detailRefresh;
  late final FamilyPlanningController controller;

  void refreshDetails() {
    if (controller.disposed || currentUid() != uid) return;
    detailRefresh?.cancel();
    detailRefresh = Timer(const Duration(milliseconds: 80), () {
      unawaited(controller.refresh());
    });
  }

  void watchGrant(DocumentReference<Map<String, dynamic>> grant) {
    if (observedGrant == grant || controller.disposed) return;
    unawaited(grantSubscription?.cancel());
    observedGrant = grant;
    int? previousConsent;
    var hasServerSnapshot = false;
    bool isCurrent() =>
        !controller.disposed && currentUid() == uid && observedGrant == grant;
    grantSubscription = grant
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (!isCurrent() ||
                snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              return;
            }
            final data = snapshot.data();
            final revision = data?['consentRevision'];
            final consent = data?['enabled'] == true && revision is int
                ? revision
                : null;
            if (hasServerSnapshot && previousConsent == consent) return;
            if (consent == null || hasServerSnapshot) {
              controller.markUnavailable();
            }
            hasServerSnapshot = true;
            previousConsent = consent;
            refreshDetails();
          },
          onError: (Object error) {
            if (!isCurrent()) return;
            controller.markUnavailable();
            refreshDetails();
          },
        );
  }

  void replaceQueries(
    Map<
      Query<Map<String, dynamic>>,
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>
    >
    subscriptions,
    Set<Query<Map<String, dynamic>>> wanted,
    void Function() refresh,
  ) {
    if (controller.disposed || currentUid() != uid) return;
    for (final old in subscriptions.keys.toList()) {
      if (!wanted.contains(old)) unawaited(subscriptions.remove(old)!.cancel());
    }
    for (final query in wanted) {
      subscriptions.putIfAbsent(
        query,
        () => query.snapshots(includeMetadataChanges: true).listen((snapshot) {
          if (snapshot.metadata.isFromCache ||
              snapshot.metadata.hasPendingWrites) {
            return;
          }
          refresh();
        }, onError: (Object error) => refresh()),
      );
    }
  }

  void replaceDetailQueries(Set<Query<Map<String, dynamic>>> wanted) =>
      replaceQueries(detailQueries, wanted, refreshDetails);
  controller = FamilyPlanningController(
    currentUid,
    FamilyPlanSubmissionStore.lazy(() => ref.read(databaseProvider)),
    readMirror: reader == null
        ? null
        : ({
            required account,
            required view,
            required after,
            required previousOwner,
            required previousSource,
          }) async {
            final listenToDetails = typed;
            final queries = <Query<Map<String, dynamic>>>{};
            final records = await reader.read(
              account: account,
              view: view,
              after: after,
              previousOwner: previousOwner,
              previousSource: previousSource,
              observePublishedQuery: listenToDetails ? queries.add : null,
              observeGrant: listenToDetails ? watchGrant : null,
              entityKinds: activityHistory
                  ? const [
                      'activityLogs',
                      'activities',
                      'activityOccurrences',
                      'activityOccurrenceReschedules',
                      'activitySchedules',
                    ]
                  : null,
            );
            if (listenToDetails) replaceDetailQueries(queries);
            return records;
          },
    activityHistory: activityHistory,
    usesTypedRecords: true,
    readMealHistory: mealHistoryReader == null
        ? null
        : ({
            required account,
            required query,
            required category,
            required cursor,
          }) => mealHistoryReader.read(
            account: account,
            query: query,
            category: category,
            cursor: cursor,
            observeGrant: watchGrant,
            observeFirstPage: (page) => replaceDetailQueries({page}),
          ),
    mealHistory: mealHistory,
    view: home
        ? () {
            final now = DateTime.now();
            final start = DateTime(now.year, now.month, now.day);
            final end = DateTime(now.year, now.month, now.day + 1);
            return {
              'view': 'home',
              'date': DateFormat('yyyy-MM-dd', 'en').format(start),
              'startMs': start.millisecondsSinceEpoch,
              'endMs': end.millisecondsSinceEpoch,
            };
          }
        : mealId != null
        ? () => {
            'view': mealProgress ? 'mealProgress' : 'meal',
            'mealId': mealId,
            'context': context,
          }
        : ingredientId != null
        ? () => {'view': 'ingredient', 'ingredientId': ingredientId}
        : typed && activityHistory
        ? () => {'view': 'activityHistory'}
        : typed && mealCreation
        ? () => {'view': 'mealPlanning'}
        : typed && ingredientCatalog
        ? () => {'view': 'ingredientCatalog'}
        : null,
  );
  ref.onDispose(() {
    detailRefresh?.cancel();
    unawaited(grantSubscription?.cancel());
    for (final subscription in [...detailQueries.values]) {
      unawaited(subscription.cancel());
    }
    controller.dispose();
  });
  unawaited(
    Future<void>.microtask(() async {
      if (uid == null || controller.disposed) return;
      await timeMealDecision(
        home ? 'caregiver.family.home' : 'caregiver.family.load',
        () => controller.refreshAndWait(
          timing: (phase, elapsed) {
            mealDecisionTiming(
              'caregiver.family.startup.$phase',
              elapsedMs: elapsed,
            );
          },
        ),
      );
    }),
  );
  return controller;
}
