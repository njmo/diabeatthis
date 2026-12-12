import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/google_account.dart';
import '../l10n/language.dart';

/// Account deletion is handled by the administrator on request.
const privacyContactEmail = 'kontakt@diabeatthis.app';

/// Pre-filled deletion request; the account ID lets the administrator verify
/// the request against the sender's address.
Uri accountDeletionRequestUri(AppLocalizations lang, GoogleAccount account) =>
    Uri(
      scheme: 'mailto',
      path: privacyContactEmail,
      query: _encodeQuery({
        'subject': lang.deleteAccountEmailSubject,
        'body': lang.deleteAccountEmailBody(account.email ?? '', account.uid),
      }),
    );

// Uri(queryParameters:) encodes spaces as '+', which mail apps show verbatim.
String _encodeQuery(Map<String, String> values) => values.entries
    .map(
      (entry) =>
          '${Uri.encodeComponent(entry.key)}=${Uri.encodeComponent(entry.value)}',
    )
    .join('&');

/// "Request account deletion": explains what happens, then opens an email.
class AccountDeletionRequestButton extends StatelessWidget {
  const AccountDeletionRequestButton({super.key, required this.account});
  final GoogleAccount account;

  Future<void> _request(BuildContext context) async {
    final send = await showDialog<bool>(
      context: context,
      builder: (_) => const AccountDeletionRequestDialog(),
    );
    if (send != true || !context.mounted) return;
    final lang = context.lang;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (await launchUrl(accountDeletionRequestUri(lang, account))) return;
    } catch (_) {
      /* Show the address below. */
    }
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(lang.deleteAccountEmailFailed(privacyContactEmail)),
        action: SnackBarAction(
          label: lang.deleteAccountCopyAddress,
          onPressed: () =>
              Clipboard.setData(const ClipboardData(text: privacyContactEmail)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: TextButton.icon(
      key: const ValueKey('account-deletion-request-button'),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
      ),
      onPressed: () => _request(context),
      icon: const Icon(Icons.delete_forever_outlined),
      label: Text(context.lang.deleteAccountButton),
    ),
  );
}

class AccountDeletionRequestDialog extends StatelessWidget {
  const AccountDeletionRequestDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    return AlertDialog(
      icon: const Icon(Icons.delete_forever_outlined),
      title: Text(lang.deleteAccountTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(lang.deleteAccountBody(privacyContactEmail)),
          const SizedBox(height: 8),
          Text(lang.deleteAccountFamily),
          const SizedBox(height: 8),
          Text(lang.deleteAccountLocal),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton.icon(
          key: const ValueKey('account-deletion-request-send'),
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.mail_outline),
          label: Text(lang.deleteAccountSendEmail),
        ),
      ],
    );
  }
}
