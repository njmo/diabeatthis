import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../app/router/app_router.dart';
import '../../../common/auth/google_authentication_providers.dart';
import '../../../common/family/family_firestore_provider.dart';
import '../../../common/family_sync/family_planning_session_provider.dart';
import '../../../common/family_sync/presentation/family_record_page.dart';
import '../../../common/l10n/language.dart';
import '../../../common/meal_advisor/presentation/remote/meal_decision_answered_status.dart';
import '../../../core/data_sources/firestore/firestore_family_entry_paths.dart';
import '../../family_chat/presentation/family_treatment_text.dart';
import '../data/family_request_database_provider.dart';
import '../domain/family_request.dart';
import 'family_request_form.dart';
import 'meal_decision_request_response.dart';

final _familyRequestProvider = StreamProvider.autoDispose
    .family<FamilyRequest?, FamilyRequestAddress>((ref, address) {
      final database = ref.watch(familyRequestDatabaseProvider);
      return database?.watch(address) ?? Stream.value(null);
    });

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
              onOpenMeal: value.details is MealDecisionRequestDetails
                  ? () => unawaited(_openMeal(context, ref, value))
                  : null,
              onOpen:
                  value.details is TreatmentRequestDetails &&
                      const {
                        FamilyRequestStatus.pending,
                        FamilyRequestStatus.processing,
                      }.contains(value.statusAt(DateTime.now())) &&
                      onOpenTreatment != null
                  ? onOpenTreatment
                  : () => showFamilyRequestForm<void>(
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
      familyDecisionMealSessionProvider((uid: uid, mealId: details.mealId)),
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
                  showTreatmentDetails: true,
                ),
                if (value.details case TreatmentRequestDetails(
                  ingredientMirrorId: final String mirrorId,
                ))
                  TextButton.icon(
                    onPressed: () =>
                        _openIngredient(context, ref, value, mirrorId),
                    icon: const Icon(Icons.open_in_new),
                    label: Text(context.lang.ingredientDetailsTitle),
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
        address.familyId,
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
          SnackBar(content: Text(context.lang.familyChatLoadFoodsFailed)),
        );
      }
    }
  }
}

class _FamilyRequestContent extends HookWidget {
  const _FamilyRequestContent({
    required this.request,
    this.onOpen,
    this.onOpenMeal,
    this.showTreatmentDetails = false,
  });

  final FamilyRequest request;
  final VoidCallback? onOpen;
  final VoidCallback? onOpenMeal;
  final bool showTreatmentDetails;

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
    final (title, summary) = switch (request.details) {
      TreatmentRequestDetails value => (
        lang.familyChatLowTreatmentLabel,
        value.foodName,
      ),
      MealDecisionRequestDetails value => (
        lang.mealDecisionNotificationTitle,
        value.mealName,
      ),
    };
    final statusText = switch (status) {
      FamilyRequestStatus.pending =>
        showTreatmentDetails
            ? lang.familyPlanAwaitingConfirmation
            : lang.familyChatOpenTreatmentRequest,
      FamilyRequestStatus.processing => lang.commonLoading,
      FamilyRequestStatus.confirmed => lang.familyChatTreatmentAnswerAte,
      FamilyRequestStatus.rejected =>
        request.details is TreatmentRequestDetails
            ? lang.familyChatTreatmentAnswerFeelsWell
            : lang.mealDecisionRemoteDeclined,
      FamilyRequestStatus.answered => lang.mealDecisionStatusAnswered,
      FamilyRequestStatus.accepted => lang.mealDecisionRemoteAccepted,
      FamilyRequestStatus.expired => lang.familyChatTreatmentExpired,
    };
    final quantity = request.result;
    final treatment = request.details is TreatmentRequestDetails
        ? request.details as TreatmentRequestDetails
        : null;
    final treatmentAnswered =
        treatment != null &&
        (status == FamilyRequestStatus.confirmed ||
            status == FamilyRequestStatus.rejected);
    final theme = Theme.of(context);
    final outcomeColor = status == FamilyRequestStatus.confirmed
        ? (theme.brightness == Brightness.dark
              ? Colors.green.shade300
              : Colors.green.shade800)
        : theme.colorScheme.primary;
    final decision =
        quantity is MealDecisionRequestResult &&
            (status == FamilyRequestStatus.answered ||
                status == FamilyRequestStatus.accepted)
        ? quantity
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        if (summary.isNotEmpty && !(treatment != null && showTreatmentDetails))
          if (onOpenMeal == null)
            Text(summary)
          else
            TextButton(onPressed: onOpenMeal, child: Text(summary)),
        if (decision != null)
          MealDecisionAnsweredStatus(
            answer: decision.answer,
            minutes: decision.minutes ?? 0,
            message: decision.message,
            isAccepted: status == FamilyRequestStatus.accepted,
          ),
        if (treatment != null && showTreatmentDetails)
          Text(
            familyTreatmentText(
              lang,
              product: treatment.foodName,
              quantity: treatment.quantity,
              unit: treatment.unit,
              carbs: treatment.carbohydrates,
            ),
          ),
        if (treatmentAnswered)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: outcomeColor.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: outcomeColor.withValues(alpha: .35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  status == FamilyRequestStatus.confirmed
                      ? Icons.check_circle_outline
                      : Icons.sentiment_satisfied_alt_outlined,
                  size: 18,
                  color: outcomeColor,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    [
                      statusText,
                      if (status == FamilyRequestStatus.rejected)
                        lang.familyChatTreatmentNotRecorded,
                      if (quantity is TreatmentRequestResult)
                        '${NumberFormat.decimalPattern(lang.localeName).format(quantity.quantity)} '
                            '${familyTreatmentUnitLabel(treatment.unit, lang)}',
                    ].join('\n'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: outcomeColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (decision == null && !treatmentAnswered)
          if (onOpen != null)
            TextButton(onPressed: onOpen, child: Text(statusText))
          else
            Text(statusText),
        if (treatmentAnswered && onOpen != null)
          TextButton(
            onPressed: onOpen,
            child: Text(lang.familyChatOpenTreatmentRequest),
          ),
      ],
    );
  }
}
