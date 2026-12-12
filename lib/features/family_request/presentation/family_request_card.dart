import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../app/router/app_router.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family/family_firestore_provider.dart';
import '../../../common/family_sync/family_planning_session_provider.dart';
import '../../../common/family_sync/presentation/family_record_page.dart';
import '../../../common/l10n/language.dart';
import '../../../common/meal_advisor/presentation/remote/meal_decision_answered_status.dart';
import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../data/family_request_database_provider.dart';
import '../data/has_local_published_ingredient.dart';
import '../domain/family_request.dart';
import 'family_request_form.dart';
import 'meal_decision_request_response.dart';
import 'treatment_request_summary.dart';

final _familyRequestProvider = StreamProvider.autoDispose
    .family<FamilyRequest?, FamilyRequestAddress>((ref, address) {
      final database = ref.watch(familyRequestDatabaseProvider);
      return database?.watch(address) ?? Stream.value(null);
    });

bool _isRecipient(WidgetRef ref, FamilyRequest request) =>
    ref.watch(googleAccountProvider).asData?.value?.uid ==
    request.recipient.uid;

class FamilyRequestCard extends ConsumerWidget {
  const FamilyRequestCard({
    super.key,
    required this.address,
    this.onOpenTreatment,
  });

  final VoidCallback? onOpenTreatment;

  final FamilyRequestAddress address;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final request = ref.watch(_familyRequestProvider(address));
    return request.when(
      data: (value) => value == null
          ? Text(context.lang.familyChatDisabledOrNotConnected)
          : _FamilyRequestContent(
              request: value,
              isRecipient: _isRecipient(ref, value),
              onOpenMeal: value.details is MealDecisionRequestDetails
                  ? () => unawaited(_openMeal(context, ref, value))
                  : null,
              onRespond: onOpenTreatment,
              onOpenIngredient: switch (value.details) {
                TreatmentRequestDetails(
                  ingredientMirrorId: final String mirrorId,
                ) =>
                  () =>
                      unawaited(_openIngredient(context, ref, value, mirrorId)),
                _ => null,
              },
              onOpen: () => showFamilyRequestForm<void>(
                context,
                builder: (_) => SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _FamilyRequestDetails(address: address),
                  ),
                ),
              ),
            ),
      loading: () => Text(context.lang.commonLoading),
      error: (_, _) => TextButton(
        onPressed: () => ref.invalidate(_familyRequestProvider(address)),
        child: Text(context.lang.commonRetry),
      ),
    );
  }

  Future<void> _openMeal(
    BuildContext context,
    WidgetRef ref,
    FamilyRequest request,
  ) async {
    final details = request.details as MealDecisionRequestDetails;
    final uid = ref.read(googleAccountProvider).asData?.value?.uid;
    if (uid == null) return;
    if (uid == request.sender.uid) {
      await context.router.push(MealRoute(mealId: details.mealId));
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final typed =
        details.mealChangeToken != null &&
        details.mirrorConsentRevision != null;
    final subscription = container.listen(
      familyPlanningSessionProvider((
        uid: uid,
        home: false,
        mealId: details.mealId,
        context: false,
      )),
      (_, _) {},
    );
    try {
      final family = subscription.read();
      await family.refreshAndWait();
      if (!context.mounted ||
          family.owner != request.sender.uid ||
          family.source != details.sourceId ||
          (typed &&
              family.rows['meals/${details.mealId}']?['mirrorId'] !=
                  details.mealMirrorId)) {
        return;
      }
      await FamilyRecordPage.open(context, family, 'meals', details.mealId);
    } finally {
      subscription.close();
    }
  }
}

class _FamilyRequestDetails extends ConsumerWidget {
  const _FamilyRequestDetails({required this.address});

  final FamilyRequestAddress address;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(_familyRequestProvider(address))
      .when(
        data: (value) {
          if (value == null) {
            return Text(context.lang.familyChatDisabledOrNotConnected);
          }
          final database = ref.watch(familyRequestDatabaseProvider);
          final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
          final canRespond =
              value.details is MealDecisionRequestDetails &&
              (value.eligibleCaregiverKeys.isEmpty
                  ? value.recipient.uid == uid
                  : uid != null && value.claimedByUid == uid) &&
              value.statusAt(DateTime.now()) == FamilyRequestStatus.pending;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _FamilyRequestContent(
                  request: value,
                  isRecipient: _isRecipient(ref, value),
                ),
                if (canRespond && database != null)
                  MealDecisionRequestResponse(
                    address: address,
                    database: database,
                  ),
              ],
            ),
          );
        },
        loading: () => Text(context.lang.commonLoading),
        error: (_, _) => TextButton(
          onPressed: () => ref.invalidate(_familyRequestProvider(address)),
          child: Text(context.lang.commonRetry),
        ),
      );
}

Future<void> _openIngredient(
  BuildContext context,
  WidgetRef ref,
  FamilyRequest request,
  String mirrorId,
) async {
  final firestore = ref.read(familyFirestoreProvider);
  final uid = ref.read(googleAccountProvider).asData?.value?.uid;
  if (firestore == null || uid == null) return;
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    final record = (await familyEntries(
      firestore,
      request.address.familyId,
      'ingredients',
    ).doc(mirrorId).get(const GetOptions(source: Source.server))).data();
    if (!context.mounted ||
        container.read(googleAccountProvider).asData?.value?.uid != uid) {
      return;
    }
    final id = int.tryParse('${record?['id']}');
    if (id == null || record?['deleted'] == true) {
      throw StateError('Ingredient unavailable');
    }
    if (uid == request.recipient.uid) {
      final available = await hasLocalPublishedIngredient(
        container.read(databaseProvider),
        ownerUid: uid,
        sourceId: record?['sourceId'],
        id: id,
      );
      if (!context.mounted) return;
      if (!available) throw StateError('Ingredient unavailable');
      await context.router.push(IngredientRoute(ingredientId: id));
      return;
    }
    final subscription = container.listen(
      familyIngredientDetailSessionProvider((uid: uid, ingredientId: id)),
      (_, _) {},
    );
    try {
      final family = subscription.read();
      await family.refreshAndWait();
      if (!context.mounted) return;
      if (family.owner != request.recipient.uid ||
          family.rows['ingredients/$id']?['mirrorId'] != mirrorId) {
        throw StateError('Ingredient unavailable');
      }
      await FamilyRecordPage.open(context, family, 'ingredients', id);
    } finally {
      subscription.close();
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.treatmentRequestIngredientFailed)),
      );
    }
  }
}

class _FamilyRequestContent extends StatelessWidget {
  const _FamilyRequestContent({
    required this.request,
    required this.isRecipient,
    this.onOpen,
    this.onOpenMeal,
    this.onRespond,
    this.onOpenIngredient,
  });

  final FamilyRequest request;
  final bool isRecipient;
  final VoidCallback? onOpen;
  final VoidCallback? onOpenMeal;
  final VoidCallback? onRespond;
  final VoidCallback? onOpenIngredient;

  @override
  Widget build(BuildContext context) => switch (request.details) {
    final TreatmentRequestDetails treatment => TreatmentRequestSummary(
      request: request,
      treatment: treatment,
      isRecipient: isRecipient,
      onRespond: onRespond,
      onOpenIngredient: onOpenIngredient,
    ),
    final MealDecisionRequestDetails meal => _MealDecisionContent(
      request: request,
      meal: meal,
      onOpen: onOpen,
      onOpenMeal: onOpenMeal,
    ),
  };
}

class _MealDecisionContent extends HookWidget {
  const _MealDecisionContent({
    required this.request,
    required this.meal,
    this.onOpen,
    this.onOpenMeal,
  });

  final FamilyRequest request;
  final MealDecisionRequestDetails meal;
  final VoidCallback? onOpen;
  final VoidCallback? onOpenMeal;

  @override
  Widget build(BuildContext context) {
    final expiryReached = useState(false);
    useEffect(() {
      if (request.status != FamilyRequestStatus.pending) return null;
      final delay = request.expiresAt.difference(DateTime.now());
      if (delay <= Duration.zero) return null;
      final timer = Timer(delay, () => expiryReached.value = true);
      return timer.cancel;
    }, [request.expiresAt, request.status]);
    final status = request.statusAt(DateTime.now());
    final lang = context.lang;
    final statusText = switch (status) {
      FamilyRequestStatus.pending =>
        onOpen == null
            ? lang.familyPlanAwaitingConfirmation
            : lang.familyChatOpenTreatmentRequest,
      FamilyRequestStatus.processing => lang.commonLoading,
      FamilyRequestStatus.confirmed => lang.familyChatTreatmentAnswerAte,
      FamilyRequestStatus.rejected => lang.mealDecisionRemoteDeclined,
      FamilyRequestStatus.answered => lang.mealDecisionStatusAnswered,
      FamilyRequestStatus.accepted => lang.mealDecisionRemoteAccepted,
      FamilyRequestStatus.expired => lang.familyChatTreatmentExpired,
    };
    final result = request.result;
    final decision =
        result is MealDecisionRequestResult &&
            (status == FamilyRequestStatus.answered ||
                status == FamilyRequestStatus.accepted)
        ? result
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          lang.mealDecisionNotificationTitle,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (meal.mealName.isNotEmpty)
          if (onOpenMeal == null)
            Text(meal.mealName)
          else
            TextButton(onPressed: onOpenMeal, child: Text(meal.mealName)),
        if (decision != null)
          MealDecisionAnsweredStatus(
            answer: decision.answer,
            minutes: decision.minutes ?? 0,
            message: decision.message,
            isAccepted: status == FamilyRequestStatus.accepted,
          )
        else if (onOpen != null)
          TextButton(onPressed: onOpen, child: Text(statusText))
        else
          Text(statusText),
      ],
    );
  }
}
