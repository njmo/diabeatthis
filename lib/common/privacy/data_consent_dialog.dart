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
  if (await consents.has(scope)) return true;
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
  if (accepted != true) return false;
  await consents.grant(scope);
  // Settings show the new consent and its withdraw button straight away.
  container?.invalidate(dataConsentProvider(scope));
  return true;
}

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
    final body = switch (widget.scope) {
      DataConsentScope.cloud => lang.dataConsentCloudBody,
      DataConsentScope.ai => lang.dataConsentAiBody,
    };
    return AlertDialog(
      icon: const Icon(Icons.shield_outlined),
      title: Text(lang.dataConsentTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(body),
          const SizedBox(height: 8),
          Text(lang.dataConsentWithdraw),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => PrivacyInfoSheet.show(context),
              icon: const Icon(Icons.info_outline),
              label: Text(lang.dataConsentDetails),
            ),
          ),
          CheckboxListTile(
            key: const ValueKey('data-consent-checkbox'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: checked,
            onChanged: (value) => setState(() => checked = value ?? false),
            title: Text(
              lang.dataConsentCheckbox,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: const ValueKey('data-consent-accept'),
          onPressed: checked ? () => Navigator.pop(context, true) : null,
          child: Text(lang.dataConsentAccept),
        ),
      ],
    );
  }
}
