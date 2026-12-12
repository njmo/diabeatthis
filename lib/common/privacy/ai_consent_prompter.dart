import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/providers/app_router_provider.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';

/// Asks for AI consent over the current screen. Parallel AI requests share one
/// dialog. Returns false when there is no screen to ask on.
final aiConsentPrompterProvider = Provider<Future<bool> Function()>((ref) {
  Future<bool>? pending;
  return () {
    return pending ??= () async {
      try {
        final context = ref.read(appRouterProvider).navigatorKey.currentContext;
        if (context == null || !context.mounted) return false;
        final granted = await ensureDataConsent(
          context,
          DataConsentScope.ai,
          store: ref.read(dataConsentStoreProvider),
        );
        ref.invalidate(dataConsentProvider(DataConsentScope.ai));
        return granted;
      } finally {
        pending = null;
      }
    }();
  };
});
