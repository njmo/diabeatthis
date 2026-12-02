import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:intl/intl.dart';

import '../../../common/l10n/language.dart';
import '../../family_chat/domain/family_treatment_carbs.dart';
import '../../family_chat/presentation/family_treatment_text.dart';
import '../domain/family_request.dart';

/// A low-treatment request together with the child's decision: what was asked
/// for, what the child decided, how much was eaten and when.
class TreatmentRequestSummary extends HookWidget {
  const TreatmentRequestSummary({
    super.key,
    required this.request,
    required this.treatment,
    required this.isRecipient,
    this.onRespond,
    this.onOpenIngredient,
  });

  final FamilyRequest request;
  final TreatmentRequestDetails treatment;

  /// Whether the viewer is the child who was asked to eat.
  final bool isRecipient;

  /// Opens the acceptance sheet. Used only while the request is still open.
  final VoidCallback? onRespond;

  /// Opens the chosen ingredient. Null when the product was typed by hand.
  final VoidCallback? onOpenIngredient;

  @override
  Widget build(BuildContext context) {
    final expiryReached = useState(false);
    useEffect(() {
      expiryReached.value = false;
      if (request.status != FamilyRequestStatus.pending) return null;
      final delay = request.expiresAt.difference(DateTime.now());
      if (delay <= Duration.zero) return null;
      final timer = Timer(delay, () => expiryReached.value = true);
      return timer.cancel;
    }, [request.expiresAt, request.status]);

    final lang = context.lang;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final status = request.statusAt(DateTime.now());
    final open =
        status == FamilyRequestStatus.pending ||
        status == FamilyRequestStatus.processing;
    final requested = _amount(lang, treatment.quantity);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(Icons.cookie_outlined, size: 18, color: muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                lang.familyChatLowTreatmentLabel,
                style: theme.textTheme.labelLarge?.copyWith(color: muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                treatment.foodName,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (onOpenIngredient != null)
              IconButton(
                tooltip: lang.ingredientDetailsTitle,
                onPressed: onOpenIngredient,
                color: theme.colorScheme.primary,
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          lang.treatmentRequestAsked(requested),
          style: theme.textTheme.bodyMedium?.copyWith(color: muted),
        ),
        const SizedBox(height: 10),
        _decision(context, status),
        if (open && onRespond != null) ...[
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: onRespond,
            icon: const Icon(Icons.mark_chat_unread_outlined, size: 16),
            label: Text(lang.familyChatOpenTreatmentRequest),
          ),
        ],
      ],
    );
  }

  Widget _decision(BuildContext context, FamilyRequestStatus status) {
    final lang = context.lang;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final result = request.result;
    final eaten = result is TreatmentRequestResult ? result.quantity : null;
    final muted = theme.colorScheme.onSurfaceVariant;
    // Same palette as MealDecisionAnsweredStatus on the dashboard.
    const answered = Color(0xFF00A3FF);

    final (icon, color, title, lines) = switch (status) {
      FamilyRequestStatus.confirmed => (
        Icons.check_circle_rounded,
        dark ? Colors.green.shade400 : Colors.green.shade700,
        isRecipient
            ? lang.treatmentRequestEatenSelf
            : lang.treatmentRequestEatenChild,
        [
          if (eaten != null) _amount(lang, eaten),
          if (eaten != null && eaten != treatment.quantity)
            lang.treatmentRequestDifferentAmount,
        ],
      ),
      FamilyRequestStatus.rejected => (
        Icons.sentiment_satisfied_alt_outlined,
        answered,
        isRecipient
            ? lang.familyChatTreatmentAnswerFeelsWell
            : lang.treatmentRequestFeelsWellChild,
        [lang.treatmentRequestDeclinedNote],
      ),
      FamilyRequestStatus.expired => (
        Icons.schedule,
        theme.colorScheme.error,
        lang.familyChatTreatmentExpired,
        [lang.treatmentRequestNoDecision],
      ),
      FamilyRequestStatus.processing => (
        Icons.hourglass_top_rounded,
        answered,
        lang.treatmentRequestProcessing,
        [lang.treatmentRequestNotConfirmedYet],
      ),
      // The remaining statuses belong to meal decisions only.
      _ => (
        Icons.schedule_rounded,
        answered,
        isRecipient
            ? lang.treatmentRequestAwaitingSelf
            : lang.treatmentRequestAwaitingChild,
        [lang.familyChatValidUntil(_time(context, request.expiresAt))],
      ),
    };
    final decidedAt =
        status == FamilyRequestStatus.confirmed ||
            status == FamilyRequestStatus.rejected
        ? request.resolvedAt
        : null;

    return Container(
      key: ValueKey('treatment-decision-${status.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: .35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          for (final line in lines)
            Text(
              line,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          if (decidedAt != null)
            Text(
              lang.treatmentRequestDecidedAt(_time(context, decidedAt)),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
        ],
      ),
    );
  }

  /// Quantity with the whole grams that the app records for it.
  String _amount(AppLocalizations lang, double quantity) {
    final amount =
        '${NumberFormat('0.###', lang.localeName).format(quantity)} '
        '${familyTreatmentUnitLabel(treatment.unit, lang)}';
    final carbs =
        quantity *
        (treatment.carbsPerUnit ??
            treatment.carbohydrates / treatment.quantity);
    if (!carbs.isFinite || carbs < .5 || carbs > 10000) return amount;
    return lang.treatmentRequestAmount(
      amount,
      familyTreatmentRecordedCarbs(carbs),
    );
  }

  static String _time(BuildContext context, DateTime value) {
    final local = value.toLocal();
    final locale = context.lang.localeName;
    final time = DateFormat.Hm(locale).format(local);
    return DateUtils.isSameDay(local, DateTime.now())
        ? time
        : '${DateFormat.MMMd(locale).format(local)}, $time';
  }
}
