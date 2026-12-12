import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family_sync/create_caregiver_ingredient_use_case.dart';
import 'package:diabeatthis/common/family_sync/family_access_scope.dart';
import 'package:diabeatthis/common/family_sync/family_planning_session_provider.dart';
import 'package:diabeatthis/common/family_sync/firestore_caregiver_domain_writes.dart';
import 'package:diabeatthis/common/family_sync/synchronized_remote_database.dart';
import 'package:diabeatthis/common/meal/meal_write_port.dart';
import 'package:diabeatthis/common/privacy/data_consent.dart';
import 'package:diabeatthis/core/domain/database.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';
import 'package:diabeatthis/features/dashboard/domain/use_cases/watch_dashboard_meals_use_case.dart';
import 'package:diabeatthis/features/ingredients/application/create_ingredient_use_case.dart';
import 'package:diabeatthis/features/ingredients/data/drafts/ingredient_draft.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../presentation/caregiver_audit_fixture.dart';

class _ChildAccountFirestore extends Fake implements FirebaseFirestore {
  @override
  DocumentReference<Map<String, dynamic>> doc(String documentPath) {
    expect(documentPath, 'users/child/family/current');
    return _ChildAccountReference();
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ChildAccountReference extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async {
    expect(options?.source, Source.server);
    return _ChildAccountSnapshot();
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ChildAccountSnapshot extends Fake
    implements DocumentSnapshot<Map<String, dynamic>> {
  @override
  Map<String, dynamic> data() => {'familyId': 'new-family'};
}

class _Writer extends Fake implements CreateCaregiverIngredientUseCase {
  final confirmation = Completer<int>();
  var writeCount = 0;

  @override
  Future<int> call(FamilyAccessScope access, IngredientDraft draft) {
    access.requireCurrent();
    writeCount++;
    return confirmation.future;
  }
}

class _DraftTransport extends Fake implements FirestoreCaregiverDomainWrites {
  final submittedKeys = <String>[];
  var allocated = 0;
  var fail = true;
  var reject = false;

  @override
  String newOperationId() => 'draft_${++allocated}';

  @override
  Future<int> createAndWaitForId({
    required String caregiverUid,
    required String childUid,
    required String sourceId,
    required String mirrorId,
    required int consentRevision,
    required String kind,
    required Map<String, Object?> payload,
    Duration confirmationTimeout = const Duration(minutes: 2),
    Future<void>? cancelled,
  }) async {
    submittedKeys.add(mirrorId);
    if (reject) throw const CaregiverDraftRejected();
    if (fail) throw TimeoutException('Confirmation interrupted');
    return 4;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'caregiver inbox rejects the previous family before accessing entries',
    () async {
      final writes = FirestoreCaregiverDomainWrites(
        _ChildAccountFirestore(),
        () => 'child',
      );
      const oldScope = TypedFamilyMirrorScope(
        ownerUid: 'child',
        sourceId: 'same-source',
        consentRevision: 1,
        familyId: 'previous-family',
      );
      final inbox = FirestoreCaregiverOperationInbox(writes);
      await expectLater(inbox.pending(oldScope), emitsError(isA<StateError>()));
      await expectLater(
        writes.watchPending(oldScope, 'meals'),
        emitsError(isA<StateError>()),
      );
    },
  );

  test(
    'an interrupted caregiver draft keeps its key across writer instances',
    () async {
      SharedPreferences.setMockInitialValues({});
      await DataConsentStore.instance.grant(
        DataConsentScope.family,
        subject: 'parent',
      );
      final previousPlatform = SharedPreferencesAsyncPlatform.instance;
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(
        () => SharedPreferencesAsyncPlatform.instance = previousPlatform,
      );
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      final access = FamilyAccessScope(fixture.family);
      final transport = _DraftTransport();
      CreateCaregiverIngredientUseCase writer() =>
          CreateCaregiverIngredientUseCase(
            scope: (uid: 'parent', child: 'child', source: 'child-source'),
            consentRevision: 3,
            writes: transport,
          );
      const payload = <String, Object?>{'name': 'Test plan'};

      await expectLater(
        writer().createMeal(access, payload),
        throwsA(isA<TimeoutException>()),
      );
      transport.fail = false;
      expect(await writer().createMeal(access, payload), 4);
      expect(await writer().createMeal(access, payload), 4);
      expect(transport.submittedKeys, ['draft_1', 'draft_1', 'draft_2']);
      transport.reject = true;
      await expectLater(
        writer().createMeal(access, payload),
        throwsA(isA<CaregiverDraftRejected>()),
      );
      transport.reject = false;
      expect(await writer().createMeal(access, payload), 4);
      expect(transport.submittedKeys.skip(3), ['draft_3', 'draft_4']);
    },
  );

  test('caregiver without a family scope never opens Drift', () async {
    final fixture = CaregiverAuditFixture();
    addTearDown(fixture.close);
    final container = ProviderContainer(
      overrides: [
        applicationDeviceModeProvider.overrideWith(
          (_) async => ApplicationDeviceMode.caregiver,
        ),
        googleAccountProvider.overrideWith((_) => const Stream.empty()),
        familyPlanningSessionProvider.overrideWith((_, _) => fixture.family),
        databaseProvider.overrideWith(
          (_) => throw StateError('Unexpected Drift'),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(applicationDeviceModeProvider.future);

    final database = container.read(primaryDatabaseProvider);
    expect(database, isA<SynchronizedRemoteDatabase>());
    expect(await database.watchMeals().first, isEmpty);
  });

  test('an obsolete caregiver scope resolves to an empty adapter', () async {
    final fixture = CaregiverAuditFixture();
    addTearDown(fixture.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWith(
          (ref) => throw StateError('Unexpected Drift'),
        ),
        appDatabaseScopeProvider.overrideWithValue((
          role: ApplicationDeviceMode.caregiver,
          family: fixture.family,
          uid: 'parent',
          child: 'child',
          source: 'obsolete-source',
        )),
      ],
    );
    addTearDown(container.dispose);

    final database =
        container.read(primaryDatabaseProvider) as SynchronizedRemoteDatabase;
    expect(database, isNot(isA<MealWriter>()));
    expect(database, isNot(isA<MealWritePort>()));
    expect(await database.watchMeals().first, isEmpty);
    expect(await database.findMeal(1), isNull);
    expect(await database.searchIngredients('Test'), isEmpty);
    expect(database.canCreateIngredient, isFalse);
    await expectLater(database.createFamilyMeal({}), throwsStateError);
  });

  test(
    'caregiver dashboard query decodes and filters mirrored meals',
    () async {
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      fixture.family.rows.clear();
      final day = DateTime(2026, 11, 26);
      void addMeal(
        int id,
        Map<String, Object?> fields, {
        bool deleted = false,
      }) {
        fixture.family.rows['meals/$id'] = {
          'kind': 'meals',
          'id': '$id',
          'deleted': deleted,
          'payload': {
            'id': id,
            'name': 'Meal $id',
            'status': 'planned',
            ...fields,
          },
        };
      }

      addMeal(1, {'planned_day': '2026-11-27', 'carbs': 27, 'insulin': 1.5});
      addMeal(2, {'planned_day': '2026-11-25'});
      addMeal(3, {'status': 'eating', 'planned_day': '2026-11-25'});
      addMeal(4, {'status': 'eaten', 'planned_day': '2026-11-25'});
      addMeal(5, {'status': 'summarized', 'planned_day': '2026-11-26'});
      addMeal(6, {'planned_day': '2026-11-26', 'purpose': 'lowTreatment'});
      addMeal(7, {'planned_day': '2026-11-26'}, deleted: true);
      addMeal(8, {'planned_at': day.millisecondsSinceEpoch});

      final database = SynchronizedRemoteDatabase(
        FamilyAccessScope(fixture.family),
        null,
      );
      final meals = await WatchDashboardMealsUseCase(database)(day).first;
      expect(meals.map((meal) => meal.id), unorderedEquals([1, 3, 4, 8]));
      final untimed = meals.singleWhere((meal) => meal.id == 1);
      expect(untimed.carbs, 27);
      expect(untimed.insulin, 1.5);
    },
  );

  test(
    'caregiver uses the shared provider and waits for the child ID',
    () async {
      final fixture = CaregiverAuditFixture();
      addTearDown(fixture.close);
      fixture.family.complete = false;
      final writer = _Writer();
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWith(
            (ref) => throw StateError('Unexpected Drift'),
          ),
          appDatabaseScopeProvider.overrideWithValue((
            role: ApplicationDeviceMode.caregiver,
            family: fixture.family,
            uid: 'parent',
            child: 'child',
            source: 'child-source',
          )),
          caregiverIngredientCreatorProvider((
            uid: 'parent',
            child: 'child',
            source: 'child-source',
          )).overrideWith((ref) => Stream.value(writer)),
        ],
      );
      addTearDown(container.dispose);
      final listener = container.listen(primaryDatabaseProvider, (_, _) {});
      addTearDown(listener.close);
      final grant = caregiverIngredientCreatorProvider((
        uid: 'parent',
        child: 'child',
        source: 'child-source',
      ));
      await container.read(grant.future);
      final database =
          container.read(primaryDatabaseProvider) as SynchronizedRemoteDatabase;
      expect(database.canCreateIngredient, isTrue);
      final create = container.read(createIngredientUseCaseProvider);
      const draft = IngredientDraft.draft(
        name: 'Apple',
        carbsPer100g: 10,
        fiberPer100g: 2,
        fatPer100g: 1,
        proteinPer100g: 1,
        nutritionConfidence: 1,
        isReference: false,
      );
      await expectLater(create(draft), throwsStateError);
      expect(writer.writeCount, 0);
      fixture.family.complete = true;
      fixture.family.notifyListeners();
      var finished = false;
      final result = create(draft).then((ingredient) {
        finished = true;
        return ingredient;
      });
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      fixture.family.complete = false;
      fixture.family.notifyListeners();
      writer.confirmation.complete(42);
      expect((await result).id, 42);
      expect(writer.writeCount, 1);

      fixture.family.source = 'new-source';
      fixture.family.notifyListeners();
      await container.pump();
      final inactive =
          container.read(primaryDatabaseProvider) as SynchronizedRemoteDatabase;
      expect(inactive, isNot(same(database)));
      expect(await inactive.watchMeals().first, isEmpty);
      await expectLater(create(draft), throwsStateError);
      expect(writer.writeCount, 1);
    },
  );
}
