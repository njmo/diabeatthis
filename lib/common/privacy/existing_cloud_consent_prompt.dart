import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/providers/app_router_provider.dart';
import '../../core/drift/providers/database_provider.dart';
import '../../core/logger/logger.dart';
import '../app_mode/application_device_mode.dart';
import '../auth/google_authentication_providers.dart';
import '../family/family_providers.dart';
import '../l10n/language.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';
import 'withdraw_family_consent.dart';

/// Accounts that were already in a family before consent was recorded are
/// asked once per launch, until consent is given or they leave: a patient
/// still sharing data, or a caregiver linked to a family.
final existingCloudConsentPromptProvider = FutureProvider<void>((ref) async {
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final mode = ref.watch(applicationDeviceModeProvider).asData?.value;
  if (uid == null || mode == null) return;
  final store = ref.read(dataConsentStoreProvider);
  try {
    if (await store.has(DataConsentScope.family)) return;
    if (mode == ApplicationDeviceMode.patient) {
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
    } else {
      final status = await ref
          .read(secureFamilyRepositoryProvider)
          .watchStatus()
          .first
          .timeout(const Duration(seconds: 30));
      if (status.members.isEmpty) return;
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
    DataConsentScope.family,
    store: store,
  );
  ref.invalidate(dataConsentProvider(DataConsentScope.family));
  if (granted) return;
  // Declining stops sharing at once, as withdrawing would.
  if (mode == ApplicationDeviceMode.patient && store.currentSubject == uid) {
    await stopFamilySharingFor(
      ref.read(databaseProvider),
      ref.read(patientAppDatabaseProvider),
      uid,
    );
  }
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(
          mode == ApplicationDeviceMode.patient
              ? context.lang.dataConsentExistingDeclined
              : context.lang.dataConsentExistingDeclinedCaregiver,
        ),
      ),
    );
  }
});
