import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/google_authentication_providers.dart';
import '../backend/authenticated_callable_transport.dart';
import '../family/family_providers.dart';
import 'data_consent.dart';

enum DeleteAccountFailure {
  /// A child account still has linked caregivers.
  caregiversLinked,
  unavailable,
}

class DeleteAccountException implements Exception {
  const DeleteAccountException(this.failure);
  final DeleteAccountFailure failure;
}

/// Erases the signed-in user's cloud data and account on the server, then
/// signs out. Data on this phone is left for the user to clear.
class DeleteAccount {
  const DeleteAccount({
    required this.callDelete,
    required this.signOut,
    required this.consents,
  });

  final Future<void> Function() callDelete;
  final Future<void> Function() signOut;
  final DataConsentStore consents;

  Future<void> call() async {
    try {
      await callDelete();
    } on CallableFailure catch (failure) {
      throw DeleteAccountException(
        failure.rejectionCode == 'failed-precondition'
            ? DeleteAccountFailure.caregiversLinked
            : DeleteAccountFailure.unavailable,
      );
    }
    await consents.revoke(DataConsentScope.cloud);
    try {
      await signOut();
    } catch (_) {
      // The server already deleted the account; the session ends on its own.
    }
  }
}

final deleteAccountProvider = Provider.autoDispose<DeleteAccount>((ref) {
  final transport = ref.watch(authenticatedFamilyTransportProvider);
  return DeleteAccount(
    callDelete: () => transport.call('deleteAccountV1', {}),
    signOut: () => ref.read(googleAuthenticationRepositoryProvider).signOut(),
    consents: ref.read(dataConsentStoreProvider),
  );
});
