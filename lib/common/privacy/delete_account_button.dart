import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/language.dart';
import 'delete_account.dart';

/// "Delete account and cloud data" with an explicit, irreversible confirmation.
class DeleteAccountButton extends ConsumerStatefulWidget {
  const DeleteAccountButton({super.key});

  @override
  ConsumerState<DeleteAccountButton> createState() =>
      _DeleteAccountButtonState();
}

class _DeleteAccountButtonState extends ConsumerState<DeleteAccountButton> {
  bool busy = false;

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const DeleteAccountDialog(),
    );
    if (confirmed != true || !mounted) return;
    final deleteAccount = ref.read(deleteAccountProvider);
    final messenger = ScaffoldMessenger.of(context);
    final lang = context.lang;
    setState(() => busy = true);
    try {
      await deleteAccount();
      messenger.showSnackBar(SnackBar(content: Text(lang.deleteAccountDone)));
    } on DeleteAccountException catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(switch (error.failure) {
            DeleteAccountFailure.caregiversLinked =>
              lang.deleteAccountCaregiversLinked,
            DeleteAccountFailure.unavailable => lang.deleteAccountFailed,
          }),
        ),
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: const ValueKey('delete-account-button'),
        style: TextButton.styleFrom(foregroundColor: error),
        onPressed: busy ? null : _delete,
        icon: busy
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.delete_forever_outlined),
        label: Text(context.lang.deleteAccountButton),
      ),
    );
  }
}

class DeleteAccountDialog extends StatefulWidget {
  const DeleteAccountDialog({super.key});

  @override
  State<DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<DeleteAccountDialog> {
  bool understood = false;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final error = Theme.of(context).colorScheme.error;
    return AlertDialog(
      icon: Icon(Icons.delete_forever_outlined, color: error),
      title: Text(lang.deleteAccountTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(lang.deleteAccountBody),
          const SizedBox(height: 8),
          Text(lang.deleteAccountFamily),
          const SizedBox(height: 8),
          Text(lang.deleteAccountLocal),
          CheckboxListTile(
            key: const ValueKey('delete-account-understood'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: understood,
            onChanged: (value) => setState(() => understood = value ?? false),
            title: Text(lang.deleteAccountUnderstood),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: const ValueKey('delete-account-confirm'),
          style: FilledButton.styleFrom(backgroundColor: error),
          onPressed: understood ? () => Navigator.pop(context, true) : null,
          child: Text(lang.deleteAccountConfirm),
        ),
      ],
    );
  }
}
