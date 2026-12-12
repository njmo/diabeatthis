import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/providers/app_router_provider.dart';
import 'data_consent.dart';
import 'data_consent_dialog.dart';

/// Asks for an AI-related consent over the current screen. Parallel requests
/// share one dialog per purpose. Returns false when there is no screen.
final aiConsentPrompterProvider =
    Provider<Future<bool> Function(DataConsentScope)>((ref) {
      final pending = <DataConsentScope, Future<bool>>{};
      return (scope) {
        return pending[scope] ??= () async {
          try {
            final context = ref
                .read(appRouterProvider)
                .navigatorKey
                .currentContext;
            if (context == null || !context.mounted) return false;
            final granted = await ensureDataConsent(
              context,
              scope,
              store: ref.read(dataConsentStoreProvider),
            );
            ref.invalidate(dataConsentProvider(scope));
            return granted;
          } finally {
            pending.remove(scope);
          }
        }();
      };
    });
