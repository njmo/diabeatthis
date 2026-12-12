import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../features/ingredients/data/drafts/ingredient_draft.dart';
import '../planning/family_ingredient_draft_values.dart';
import 'family_access_scope.dart';
import 'firestore_caregiver_domain_writes.dart';
import 'remote_database_provider.dart';
import '../privacy/data_consent.dart';

typedef CaregiverIngredientScope = ({String uid, String child, String source});

final caregiverIngredientCreatorProvider = StreamProvider.autoDispose
    .family<CreateCaregiverIngredientUseCase?, CaregiverIngredientScope>((
      ref,
      scope,
    ) async* {
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      if (remote == null ||
          !remote.canPublish ||
          remote.currentUid() != scope.uid) {
        yield null;
        return;
      }

      Completer<void>? cancelled;
      void cancelWriter() {
        cancelled?.complete();
        cancelled = null;
      }

      ref.onDispose(cancelWriter);
      int? activeRevision;
      var initialized = false;
      try {
        final familyId = await readFamilyEntryScope(
          remote.firestore,
          scope.uid,
        );
        await for (final grant in familyPublicationGrant(
          remote.firestore,
          familyId,
          scope.source,
        ).snapshots(includeMetadataChanges: true)) {
          if (remote.currentUid() != scope.uid) {
            cancelWriter();
            yield null;
            return;
          }
          if (grant.metadata.isFromCache || grant.metadata.hasPendingWrites) {
            continue;
          }
          final data = grant.data();
          final revision = data?['consentRevision'];
          final nextRevision =
              data?['enabled'] == true && revision is int && revision > 0
              ? revision
              : null;
          if (initialized && activeRevision == nextRevision) continue;
          initialized = true;
          activeRevision = nextRevision;
          cancelWriter();
          if (nextRevision == null) {
            yield null;
            continue;
          }
          final writerCancelled = Completer<void>();
          cancelled = writerCancelled;
          yield CreateCaregiverIngredientUseCase(
            scope: scope,
            consentRevision: nextRevision,
            writes: remote.caregiverWrites,
            cancelled: writerCancelled.future,
            isCurrent: () => !writerCancelled.isCompleted,
          );
        }
      } on FirebaseException {
        cancelWriter();
        yield null;
      } finally {
        cancelWriter();
      }
    });

class CreateCaregiverIngredientUseCase {
  CreateCaregiverIngredientUseCase({
    required this.scope,
    required this.consentRevision,
    required this.writes,
    this.cancelled,
    this.isCurrent,
  });

  final CaregiverIngredientScope scope;
  final int consentRevision;
  final FirestoreCaregiverDomainWrites writes;
  final Future<void>? cancelled;
  final bool Function()? isCurrent;
  final Map<String, Future<int>> _unconfirmedOperations = {};

  Future<int> call(FamilyAccessScope access, IngredientDraft draft) => _create(
    access,
    kind: 'ingredient',
    payload: familyIngredientDraftValues(draft),
  );

  Future<int> createMeal(
    FamilyAccessScope access,
    Map<String, Object?> payload,
  ) => _create(access, kind: 'meals', payload: payload);

  Future<int> createActivity(
    FamilyAccessScope access,
    Map<String, Object?> payload,
  ) => _create(access, kind: 'activities', payload: payload);

  Future<int> createActivitySchedule(
    FamilyAccessScope access,
    Map<String, Object?> payload,
  ) => _create(access, kind: 'activitySchedules', payload: payload);

  Future<int> createActivitySession(
    FamilyAccessScope access,
    Map<String, Object?> payload, {
    required bool scheduled,
  }) => _create(
    access,
    kind: scheduled ? 'activityOccurrences' : 'activityLogs',
    payload: payload,
  );

  Future<int> _create(
    FamilyAccessScope access, {
    required String kind,
    required Map<String, Object?> payload,
  }) async {
    access.requireCurrent(complete: false);
    if (isCurrent?.call() == false ||
        access.uid != scope.uid ||
        access.owner != scope.child ||
        access.source != scope.source) {
      throw StateError('Family scope changed');
    }
    final fingerprint = sha256.convert(
      utf8.encode(
        jsonEncode([
          scope.uid,
          scope.child,
          scope.source,
          consentRevision,
          kind,
          payload,
        ]),
      ),
    );
    final key = 'family.caregiver.pendingDraft.$fingerprint';
    return _unconfirmedOperations.putIfAbsent(key, () async {
      try {
        return await _writeDraft(key, access, kind, payload);
      } finally {
        _unconfirmedOperations.remove(key);
      }
    });
  }

  Future<int> _writeDraft(
    String key,
    FamilyAccessScope access,
    String kind,
    Map<String, Object?> payload,
  ) async {
    final preferences = SharedPreferencesAsync();
    var operationId = await preferences.getString(key);
    if (operationId == null) {
      operationId = writes.newOperationId();
      await preferences.setString(key, operationId);
    }
    access.requireCurrent(complete: false);
    if (isCurrent?.call() == false) throw StateError('Family scope changed');
    // A caregiver who withdrew family consent no longer adds the child's data.
    if (!await DataConsentStore.instance.has(
      DataConsentScope.family,
      subject: scope.uid,
      fresh: true,
    )) {
      throw StateError('Family consent withdrawn');
    }
    final int id;
    try {
      id = await writes.createAndWaitForId(
        caregiverUid: scope.uid,
        childUid: scope.child,
        sourceId: scope.source,
        mirrorId: operationId,
        consentRevision: consentRevision,
        kind: kind,
        payload: payload,
        cancelled: cancelled,
      );
    } on CaregiverDraftRejected {
      await preferences.remove(key);
      rethrow;
    }
    access.requireCurrent(complete: false);
    if (isCurrent?.call() == false) throw StateError('Family scope changed');
    await preferences.remove(key);
    return id;
  }
}
