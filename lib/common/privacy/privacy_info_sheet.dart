import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/language.dart';
import '../widgets/responsive_bottom_sheet.dart';

/// Public privacy policy for the given UI language.
Uri privacyPolicyUri(Locale locale) => Uri.https(
  'diabeatthis.app',
  locale.languageCode == 'pl' ? '/privacy/' : '/en/privacy/',
);

/// Short, plain-language summary of how the app stores data (GDPR art. 13
/// information), with a link to the full policy on the website.
class PrivacyInfoSheet extends StatelessWidget {
  const PrivacyInfoSheet({super.key});

  static Future<void> show(BuildContext context) {
    // Read now: the opening widget may be gone while the sheet is open.
    final locale = Localizations.localeOf(context);
    return showResponsiveBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Localizations.override(
        context: sheetContext,
        locale: locale,
        child: const PrivacyInfoSheet(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final theme = Theme.of(context);
    final sections = [
      (
        Icons.phone_android_outlined,
        lang.privacyInfoLocalTitle,
        lang.privacyInfoLocalBody,
      ),
      (
        Icons.family_restroom_outlined,
        lang.privacyInfoCloudTitle,
        lang.privacyInfoCloudBody,
      ),
      (
        Icons.cloud_upload_outlined,
        lang.privacyInfoBackupTitle,
        lang.privacyInfoBackupBody,
      ),
      (
        Icons.auto_awesome_outlined,
        lang.privacyInfoAiTitle,
        lang.privacyInfoAiBody,
      ),
      (
        Icons.block_outlined,
        lang.privacyInfoNoTrackingTitle,
        lang.privacyInfoNoTrackingBody,
      ),
      (
        Icons.verified_user_outlined,
        lang.privacyInfoDeleteTitle,
        lang.privacyInfoDeleteBody,
      ),
      (
        Icons.medical_information_outlined,
        lang.privacyInfoLimitsTitle,
        lang.privacyInfoLimitsBody,
      ),
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.shield_outlined, color: theme.colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      lang.privacyInfoTitle,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(lang.privacyInfoIntro, style: theme.textTheme.bodyMedium),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('privacy-info-policy-top'),
                  onPressed: () => _openPolicy(context),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(lang.privacyInfoPolicy),
                ),
              ),
              for (final (icon, title, body) in sections)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(icon, size: 22, color: theme.colorScheme.primary),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: theme.textTheme.titleSmall),
                            const SizedBox(height: 2),
                            Text(body, style: theme.textTheme.bodyMedium),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: () => _openPolicy(context),
                icon: const Icon(Icons.open_in_new),
                label: Text(lang.privacyInfoPolicy),
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(lang.privacyInfoClose),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openPolicy(BuildContext context) async {
    final uri = privacyPolicyUri(Localizations.localeOf(context));
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      /* Report launch failure below. */
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.privacyInfoPolicyFailed)),
      );
    }
  }
}

/// Entry point placed in the setup wizard and in settings.
class PrivacyInfoButton extends StatelessWidget {
  const PrivacyInfoButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton.icon(
    key: const ValueKey('privacy-info-button'),
    onPressed: () => PrivacyInfoSheet.show(context),
    icon: const Icon(Icons.shield_outlined),
    label: Text(context.lang.privacyInfoButton),
  );
}
