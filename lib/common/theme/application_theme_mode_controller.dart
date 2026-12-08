import 'dart:async';

import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/data/provider/shared_prefs_provider.dart';
import '../../features/settings/application/sync_account_cloud_settings.dart';
import '../../features/settings/data/account_cloud_settings.dart';

export '../../features/settings/application/sync_account_cloud_settings.dart'
    show applicationThemeModeKey;

part 'application_theme_mode_controller.g.dart';

@Riverpod(keepAlive: true)
class ApplicationThemeModeController extends _$ApplicationThemeModeController {
  @override
  Future<ThemeMode> build() async {
    final prefs = await ref.watch(sharedPrefsProvider.future);
    final stored = prefs.getString(applicationThemeModeKey);
    return ThemeMode.values.firstWhere(
      (mode) => mode.name == stored,
      orElse: () => ThemeMode.system,
    );
  }

  Future<void> setMode(ThemeMode mode, {bool syncToCloud = true}) async {
    final sync = !syncToCloud
        ? null
        : ref
              .read(syncAccountCloudSettingsProvider)
              .prepare(
                (existing) => AccountCloudSettings(
                  language: existing.language,
                  theme: AccountCloudTheme.values.byName(mode.name),
                  residenceCountry: existing.residenceCountry,
                ),
              );
    final prefs = await ref.read(sharedPrefsProvider.future);
    final saved = await prefs.setString(applicationThemeModeKey, mode.name);
    if (!saved) throw StateError('Could not save application theme mode.');
    state = AsyncData(mode);
    if (sync != null) unawaited(sync(prefs));
  }
}
