import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../l10n/language.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';
import 'withdraw_family_consent.dart';

/// Shows when each consent was given and lets the user give or withdraw it as
/// easily (GDPR art. 7(3)). Every purpose looks and works the same.
class DataConsentSettings extends ConsumerWidget {
  const DataConsentSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = context.lang;
    final store = ref.read(dataConsentStoreProvider);

    Future<void> revoke(DataConsentScope scope) async {
      final subject = store.currentSubject;
      final texts = consentTexts(lang, scope);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: Text(texts.revokeTitle),
          content: Text(texts.revokeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(dialogContext.lang.consentRevokeBack),
            ),
            FilledButton(
              key: const ValueKey('data-consent-revoke-confirm'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(dialogContext.lang.dataConsentRevoke),
            ),
          ],
        ),
      );
      // Another account signed in meanwhile: its consent stays untouched.
      if (confirmed != true || store.currentSubject != subject) return;
      if (scope == DataConsentScope.family) {
        await withdrawFamilyConsent(ref, subject: subject);
      } else {
        await store.revoke(scope, subject: subject);
      }
      ref.invalidate(dataConsentProvider(scope));
    }

    Widget row(DataConsentScope scope) {
      final record = ref.watch(dataConsentProvider(scope)).asData?.value;
      final given = record != null && record.isCurrent;
      final texts = consentTexts(lang, scope);
      // Same switch rows as the rest of Settings: turning one on asks for the
      // consent, turning it off asks to confirm the withdrawal.
      return SwitchListTile.adaptive(
        key: ValueKey('data-consent-row-${scope.name}'),
        contentPadding: EdgeInsets.zero,
        title: Text(texts.label),
        subtitle: Text(
          given
              ? lang.dataConsentGrantedOn(
                  DateFormat.yMd(
                    lang.localeName,
                  ).add_Hm().format(record.grantedAt),
                )
              : lang.consentNotGiven,
        ),
        value: given,
        onChanged: (on) async {
          if (!on) return revoke(scope);
          await ensureDataConsent(context, scope, store: store);
          ref.invalidate(dataConsentProvider(scope));
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final scope in DataConsentScope.values) row(scope)],
    );
  }
}
