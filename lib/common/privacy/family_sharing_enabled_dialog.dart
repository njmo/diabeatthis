import 'package:flutter/material.dart';

import '../l10n/language.dart';
import 'privacy_info_sheet.dart';

/// Confirms what the family can see right after sharing is turned on.
class FamilySharingEnabledDialog extends StatelessWidget {
  const FamilySharingEnabledDialog({super.key});

  static Future<void> show(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => const FamilySharingEnabledDialog(),
  );

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
    return AlertDialog(
      icon: const Icon(Icons.family_restroom_outlined),
      title: Text(lang.familySharingEnabledTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          point(Icons.visibility_outlined, lang.familySharingEnabledShared),
          point(
            Icons.monitor_heart_outlined,
            lang.familySharingEnabledNotShared,
          ),
          point(Icons.toggle_off_outlined, lang.familySharingEnabledTurnOff),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => PrivacyInfoSheet.show(context),
              icon: const Icon(Icons.info_outline),
              label: Text(lang.dataConsentDetails),
            ),
          ),
        ],
      ),
      actions: [
        FilledButton(
          key: const ValueKey('family-sharing-enabled-ok'),
          onPressed: () => Navigator.pop(context),
          child: Text(lang.setupUnderstood),
        ),
      ],
    );
  }
}
