import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../l10n/language.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';
import 'withdraw_cloud_consent.dart';

/// Shows when each consent was given and lets the user withdraw it as easily
/// as it was given (GDPR art. 7(3)).
class DataConsentSettings extends ConsumerWidget {
  const DataConsentSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = context.lang;
    final ai = ref
        .watch(dataConsentProvider(DataConsentScope.ai))
        .asData
        ?.value;
    final cloud = ref
        .watch(dataConsentProvider(DataConsentScope.cloud))
        .asData
        ?.value;
    String status(DataConsentRecord? record, String missing) =>
        record != null && record.isCurrent
        ? lang.dataConsentGrantedOn(
            DateFormat.yMd(lang.localeName).add_Hm().format(record.grantedAt),
          )
        : missing;
    final store = ref.read(dataConsentStoreProvider);
    void refresh(DataConsentScope scope) =>
        ref.invalidate(dataConsentProvider(scope));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('data-consent-ai-switch'),
          contentPadding: EdgeInsets.zero,
          title: Text(lang.dataConsentAiSwitch),
          subtitle: Text(status(ai, lang.dataConsentAiNotGiven)),
          value: ai?.isCurrent ?? false,
          onChanged: (value) async {
            if (value) {
              await ensureDataConsent(
                context,
                DataConsentScope.ai,
                store: store,
              );
            } else {
              await store.revoke(DataConsentScope.ai);
            }
            refresh(DataConsentScope.ai);
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(lang.dataConsentCloudLabel),
          subtitle: Text(status(cloud, lang.dataConsentCloudNotGiven)),
          trailing: cloud?.isCurrent ?? false
              ? TextButton(
                  key: const ValueKey('data-consent-cloud-revoke'),
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: Text(dialogContext.lang.dataConsentRevokeTitle),
                        content: Text(
                          dialogContext.lang.dataConsentCloudRevokeBody,
                        ),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, false),
                            child: Text(
                              MaterialLocalizations.of(
                                dialogContext,
                              ).cancelButtonLabel,
                            ),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialogContext, true),
                            child: Text(dialogContext.lang.dataConsentRevoke),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    await withdrawCloudConsent(ref);
                    refresh(DataConsentScope.cloud);
                  },
                  child: Text(lang.dataConsentRevoke),
                )
              : TextButton(
                  key: const ValueKey('data-consent-cloud-grant'),
                  onPressed: () async {
                    await ensureDataConsent(
                      context,
                      DataConsentScope.cloud,
                      store: store,
                    );
                    refresh(DataConsentScope.cloud);
                  },
                  child: Text(lang.dataConsentGrant),
                ),
        ),
      ],
    );
  }
}
