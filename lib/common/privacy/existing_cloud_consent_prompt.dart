import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/providers/app_router_provider.dart';
import '../../core/drift/providers/database_provider.dart';
import '../../core/logger/logger.dart';
import '../app_mode/application_device_mode.dart';
import '../auth/google_authentication_providers.dart';
import '../l10n/language.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';

/// Phones that were already sharing family data before consent was recorded
/// are asked once per launch, until consent is given or sharing is turned off.
final existingCloudConsentPromptProvider = FutureProvider<void>((ref) async {
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final mode = ref.watch(applicationDeviceModeProvider).asData?.value;
  if (uid == null || mode != ApplicationDeviceMode.patient) return;
  final store = ref.read(dataConsentStoreProvider);
  try {
    if (await store.has(DataConsentScope.cloud)) return;
    final row = await ref
        .read(databaseProvider)
        .customSelect(
          'SELECT owner_uid, enabled FROM family_sync_identity WHERE singleton=1',
        )
        .getSingleOrNull();
    if (row == null ||
        row.readNullable<String>('owner_uid') != uid ||
        row.read<int>('enabled') != 1) {
      return;
    }
  } catch (error) {
    Log.w('Privacy', 'Could not check existing family sharing: $error');
    return;
  }
  await WidgetsBinding.instance.endOfFrame;
  final context = ref.read(appRouterProvider).navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  final granted = await ensureDataConsent(
    context,
    DataConsentScope.cloud,
    store: store,
  );
  ref.invalidate(dataConsentProvider(DataConsentScope.cloud));
  if (!granted && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(context.lang.dataConsentExistingDeclined),
      ),
    );
  }
});
