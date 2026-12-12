import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/language.dart';
import 'data_consent.dart';
import 'privacy_info_sheet.dart';

/// Returns true when consent for [scope] is already recorded or the user gives
/// it now. Nothing is sent before this returns true.
Future<bool> ensureDataConsent(
  BuildContext context,
  DataConsentScope scope, {
  DataConsentStore? store,
}) async {
  final consents = store ?? DataConsentStore.instance;
  // The account is fixed before asking: a sign-in change while the dialog is
  // open must not record the answer for someone else.
  final subject = consents.currentSubject;
  if (await consents.has(scope, subject: subject)) return true;
  if (!context.mounted) return false;
  // Taken now: the caller may be gone when the dialog closes.
  ProviderContainer? container;
  try {
    container = ProviderScope.containerOf(context, listen: false);
  } catch (_) {
    container = null;
  }
  final accepted = await showDialog<bool>(
    context: context,
    builder: (_) => DataConsentDialog(scope: scope),
  );
  if (accepted != true || consents.currentSubject != subject) return false;
  await consents.grant(scope, subject: subject);
  // Settings show the new consent and its withdraw button straight away.
  container?.invalidate(dataConsentProvider(scope));
  return true;
}

/// The texts that describe one consent purpose.
typedef ConsentTexts = ({
  IconData icon,
  String title,
  String label,
  List<(String, String)> answers,
  String checkbox,
  String revokeTitle,
  String revokeBody,
});

ConsentTexts consentTexts(AppLocalizations lang, DataConsentScope scope) =>
    switch (scope) {
      DataConsentScope.family => (
        icon: Icons.family_restroom_outlined,
        title: lang.consentFamilyTitle,
        label: lang.consentFamilyLabel,
        answers: [
          (lang.consentQFamilyWhat, lang.consentFamilyWhat),
          (lang.consentQWhere, lang.consentCloudWhere),
        ],
        checkbox: lang.consentFamilyCheckbox,
        revokeTitle: lang.consentRevokeFamilyTitle,
        revokeBody: lang.consentRevokeFamilyBody,
      ),
      DataConsentScope.backup => (
        icon: Icons.cloud_upload_outlined,
        title: lang.consentBackupTitle,
        label: lang.consentBackupLabel,
        answers: [
          (lang.consentQWhatSaved, lang.consentBackupWhat),
          (lang.consentQWho, lang.consentBackupWho),
          (lang.consentQWhere, lang.consentCloudWhere),
        ],
        checkbox: lang.consentBackupCheckbox,
        revokeTitle: lang.consentRevokeBackupTitle,
        revokeBody: lang.consentRevokeBackupBody,
      ),
      DataConsentScope.ai => (
        icon: Icons.auto_awesome_outlined,
        title: lang.consentAiTitle,
        label: lang.consentAiLabel,
        answers: [
          (lang.consentQWhatSent, lang.consentAiWhat),
          (lang.consentQToWhom, lang.consentAiToWhom),
        ],
        checkbox: lang.consentAiCheckbox,
        revokeTitle: lang.consentRevokeAiTitle,
        revokeBody: lang.consentRevokeAiBody,
      ),
      DataConsentScope.icons => (
        icon: Icons.image_search_outlined,
        title: lang.consentIconsTitle,
        label: lang.consentIconsLabel,
        answers: [
          (lang.consentQWhatSent, lang.consentIconsWhat),
          (lang.consentQToWhom, lang.consentIconsToWhom),
        ],
        checkbox: lang.consentIconsCheckbox,
        revokeTitle: lang.consentRevokeIconsTitle,
        revokeBody: lang.consentRevokeIconsBody,
      ),
    };

class DataConsentDialog extends StatefulWidget {
  const DataConsentDialog({super.key, required this.scope});
  final DataConsentScope scope;

  @override
  State<DataConsentDialog> createState() => _DataConsentDialogState();
}

class _DataConsentDialogState extends State<DataConsentDialog> {
  bool checked = false;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final theme = Theme.of(context);
    final texts = consentTexts(lang, widget.scope);
    Widget answer(String question, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(text, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
    return AlertDialog(
      icon: Icon(texts.icon),
      title: Text(texts.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (question, text) in texts.answers) answer(question, text),
          answer(lang.consentQController, lang.consentController),
          Text(lang.consentFooter, style: theme.textTheme.bodySmall),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => PrivacyInfoSheet.show(context),
              icon: const Icon(Icons.info_outline),
              label: Text(lang.privacyInfoButton),
            ),
          ),
          CheckboxListTile(
            key: const ValueKey('data-consent-checkbox'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: checked,
            onChanged: (value) => setState(() => checked = value ?? false),
            title: Text(
              texts.checkbox,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      actions: [
        // Both answers side by side and equally easy to choose.
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('data-consent-decline'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => Navigator.pop(context, false),
                child: Text(lang.consentDecline, textAlign: TextAlign.center),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                key: const ValueKey('data-consent-accept'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: checked ? () => Navigator.pop(context, true) : null,
                child: Text(
                  lang.dataConsentAccept,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
