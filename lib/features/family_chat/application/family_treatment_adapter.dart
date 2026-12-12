import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../common/app_mode/application_device_mode.dart';
import '../../../common/family_sync/active_child_device_guard.dart';
import '../../../core/data/provider/initial_configuration_provider.dart';
import '../../../core/data/provider/shared_prefs_provider.dart';
import '../../../core/domain/model/low_treatment_context.dart';
import '../../../core/domain/model/meal.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../family_request/data/family_request_database_provider.dart';
import '../../family_request/data/firestore_family_request_database.dart';
import '../../ingredients/data/drafts/ingredient_draft.dart';
import '../../ingredients/data/drafts/ingredient_portion_draft.dart';
import '../../low_treatment/application/save_recorded_low_treatment_use_case.dart';
import '../../low_treatment/application/snooze_aaps_carbs_request.dart';
import '../../low_treatment/data/drafts/low_treatment_context_draft.dart';
import '../../low_treatment/data/providers/aaps_carbs_request_episode_store_provider.dart';
import '../../low_treatment/data/repositories/family_treatment_journal.dart';
import '../../low_treatment/domain/models/aaps_carbs_request_episode.dart';
import '../../meals/data/drafts/meal_draft.dart';
import '../../portions/data/drafts/portion_draft.dart';
import '../data/family_chat_database.dart';
import '../data/family_chat_notification_platform.dart';
import '../data/firestore_family_chat_reads.dart';
import '../domain/family_treatment_authorization.dart';
import '../domain/family_treatment_carbs.dart';
import 'controllers/family_chat_session.dart';
import 'family_chat_background.dart';
import 'use_cases/confirm_family_treatment.dart';
import '../../../common/privacy/data_consent.dart';

final familyTreatmentExecutorProvider = Provider.autoDispose
    .family<ConfirmFamilyTreatment, FamilyChatSession>((ref, session) {
      final scope = session.scope;
      return createFamilyTreatmentExecutor(
        ref,
        chatDb: session.db,
        currentUid: () => Firebase.apps.isEmpty
            ? null
            : FirebaseAuth.instance.currentUser?.uid,
        admitted: () =>
            scope != null &&
            session.active &&
            session.enabled &&
            session.scope == scope,
      );
    });

/// Both foreground and notification isolates use their one clinical connection
/// for the journal, clinical save, handoff and upload enqueue transaction.
ConfirmFamilyTreatment createFamilyTreatmentExecutor(
  Ref ref, {
  required FamilyChatDatabase chatDb,
  required String? Function() currentUid,
  bool Function()? admitted,
  Map<String, dynamic>? expectedGuard,
  FamilyTreatmentAuthorization? Function()? observedAuthorization,
  FirestoreFamilyChatReads? configurationReader,
}) {
  final medical = ref.watch(databaseProvider);
  final save = ref.watch(saveRecordedLowTreatmentUseCaseProvider);
  final requests = ref.watch(aapsCarbsRequestEpisodeStoreProvider);
  return ConfirmFamilyTreatment(
    chatDb: chatDb,
    journal: FamilyTreatmentJournal(medical),
    currentUid: currentUid,
    requestDatabase: configurationReader == null
        ? ref.watch(familyRequestDatabaseProvider)
        : FirestoreFamilyRequestDatabase(configurationReader.firestore),
    observedAuthorization: observedAuthorization,
    onCommitted: (confirmedAt) async {
      if (confirmedAt != null) {
        await snoozeAapsCarbsRequest(
          at: DateTime.fromMillisecondsSinceEpoch(confirmedAt),
        );
      }
    },
    onPrepared: (id, guard) async {
      final notice = familyChatNotice(guard['scope'] as String, id);
      await chatDb.withChatGuard(
        guard,
        () => chatDb.rememberNotification(
          guard['scope'] as String,
          notice.id,
          guard['stamp'] as String,
          tag: notice.tag,
        ),
      );
      await FamilyChatNotificationPlatform.cancel(chatDb, [
        notice,
      ], keepTrying: () => false);
    },
    clinicalAuthorized: (uid) async {
      final prefs = await ref.read(sharedPrefsProvider.future);
      await prefs.reload();
      if (expectedGuard != null) {
        final guard = await chatDb.activeChat();
        if (guard['enabled'] != true ||
            [
              'uid',
              'scope',
              'stamp',
            ].any((key) => guard[key] != expectedGuard[key])) {
          return false;
        }
      }
      if (!ref.mounted ||
          admitted?.call() == false ||
          currentUid() != uid ||
          !hasInitialConfiguration(prefs) ||
          deviceModeFromPreferences(prefs) != ApplicationDeviceMode.patient) {
        return false;
      }
      final identity = await medical
          .customSelect(
            'SELECT owner_uid, conflict_state FROM family_sync_identity WHERE singleton=1',
          )
          .getSingleOrNull();
      return currentUid() == uid &&
          admitted?.call() != false &&
          // Confirmations go to the family: only with family consent.
          await DataConsentStore.instance.has(
            DataConsentScope.family,
            subject: uid,
            fresh: true,
          ) &&
          identity?.readNullable<String>('owner_uid') == uid &&
          identity?.readNullable<String>('conflict_state') == null &&
          await ref.read(familyDeviceAdmissionProvider)(uid) &&
          ref.mounted &&
          currentUid() == uid &&
          admitted?.call() != false;
    },
    save: (snapshot, confirmedAt) async {
      if (confirmedAt == null) {
        throw StateError('Confirm the consumption time again');
      }
      final sourcePerUnit = (snapshot['carbsPerUnit'] as num).toDouble();
      final nutrition = familyTreatmentNutritionCarbs(
        (snapshot['quantity'] as num).toDouble() * sourcePerUnit,
      );
      final delivery = familyTreatmentRecordedCarbs(nutrition);
      if (snapshot['carbs'] != nutrition ||
          snapshot['deliveryCarbs'] != delivery) {
        throw StateError(
          'Server carbohydrate record does not match the frozen conversion',
        );
      }
      final time = DateTime.fromMillisecondsSinceEpoch(confirmedAt);
      var draft = familyTreatmentDraft(snapshot, time);
      final episode = await requests.load().catchError(
        (Object _) => const AapsCarbsRequestEpisode.empty(),
      );
      final observedAt = episode.lastAcceptedStatusAt;
      if (!episode.acknowledged &&
          (episode.activeCarbsReq ?? 0) > 0 &&
          observedAt != null &&
          !observedAt.isAfter(time) &&
          time.difference(observedAt) <= const Duration(minutes: 5) &&
          episode.matchesSuggestionAt(observedAt)) {
        draft = draft.copyWith(
          reason: LowTreatmentReason.carbsReq,
          suggestedCarbs: episode.activeCarbsReq,
          suggestionAt: observedAt,
          deviceStatusDate: observedAt,
        );
      }
      final result = await save(
        draft,
        eatenAt: time,
        logContent: false,
        suggestMissingIcons: false,
        carbohydrateRecord: (nutrition: nutrition, delivery: delivery),
      );
      return result.context.mealId;
    },
  );
}

LowTreatmentContextDraft familyTreatmentDraft(
  Map<String, dynamic> snapshot,
  DateTime confirmedAt,
) {
  final reference = snapshot['unit'] == 'portion';
  final carbs = (snapshot[reference ? 'carbsPerUnit' : 'carbsPer100g'] as num)
      .toDouble();
  final amount = (snapshot[reference ? 'quantity' : 'grams'] as num).toDouble();
  if (!carbs.isFinite ||
      carbs <= 0 ||
      carbs > 100 ||
      !amount.isFinite ||
      amount <= 0) {
    throw StateError('Invalid frozen treatment conversion');
  }
  return LowTreatmentContextDraft(
    source: LowTreatmentContextSource.familyChat,
    reason: LowTreatmentReason.manual,
    meal: MealDraft(
      name: '',
      plannedAt: confirmedAt,
      purpose: MealPurpose.lowTreatment,
      status: 'confirmed',
      mealIngredients: [
        MealIngredientsDraft(
          ingredient: IngredientDraft.draft(
            name: snapshot['foodName'] as String,
            carbsPer100g: carbs,
            fatPer100g: 0,
            fiberPer100g: 0,
            proteinPer100g: 0,
            nutritionConfidence: 1,
            isReference: reference,
          ),
          ingredientPortion: const IngredientPortionDraft(
            portion: PortionSelection.empty(),
            amount: 1,
          ),
          amount: amount,
          quantityConfidence: 1,
          entryType: 'planned',
          consumedAmount: null,
          consumedConfidence: null,
        ),
      ],
    ),
  );
}
