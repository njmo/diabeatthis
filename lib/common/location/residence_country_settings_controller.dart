import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/provider/shared_prefs_provider.dart';
import '../../features/settings/application/sync_account_cloud_settings.dart';
import '../../features/settings/data/account_cloud_settings.dart';
import 'residence_country_provider.dart';

final residenceCountrySettingsControllerProvider = Provider(
  (ref) => ResidenceCountrySettingsController(ref),
);

class ResidenceCountrySettingsController {
  const ResidenceCountrySettingsController(this.ref);
  final Ref ref;
  Future<void> save(String? country, {bool syncToCloud = true}) async {
    final value = country?.trim();
    if (value != null && value.isEmpty) {
      throw ArgumentError('A country is required');
    }
    final sync =
        syncToCloud && AccountCloudSettings.isValidResidenceCountry(value)
        ? ref
              .read(syncAccountCloudSettingsProvider)
              .prepare(
                (existing) => AccountCloudSettings(
                  language: existing.language,
                  theme: existing.theme,
                  residenceCountry: value,
                ),
              )
        : null;
    final prefs = await ref.read(sharedPrefsProvider.future);
    final saved = value == null
        ? await prefs.remove(residenceCountryKey)
        : await prefs.setString(residenceCountryKey, value);
    if (!saved) throw StateError('Country preference was not saved');
    if (sync != null) unawaited(sync(prefs));
    if (ref.mounted) ref.invalidate(residenceCountryOverrideProvider);
  }
}
