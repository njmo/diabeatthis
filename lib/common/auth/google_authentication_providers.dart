import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'firebase_google_authentication_repository.dart';
import 'google_account.dart';
import 'google_authentication_repository.dart';

final googleAuthenticationRepositoryProvider =
    Provider<GoogleAuthenticationRepository>(
      (ref) => FirebaseGoogleAuthenticationRepository(),
    );
final googleAccountProvider = StreamProvider<GoogleAccount?>(
  (ref) => ref.watch(googleAuthenticationRepositoryProvider).watchAccount(),
);

// Read at the moment an asynchronous operation checks account ownership.
final currentFirebaseUidProvider = Provider<String? Function()>((ref) {
  return () =>
      Firebase.apps.isEmpty ? null : FirebaseAuth.instance.currentUser?.uid;
});
