import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../core/logger/logger.dart';
import '../../core/firebase/local_family_firebase.dart';
import '../../core/notifications/family_push_token_retirement.dart';
import '../../features/family_chat/data/family_chat_guard_fence.dart';
import '../../features/family_chat/data/firestore_family_push_devices.dart';
import '../../firebase_options.dart';
import '../app_mode/application_device_mode.dart';
import 'google_account.dart';
import 'google_authentication_repository.dart';

class FirebaseGoogleAuthenticationRepository
    implements GoogleAuthenticationRepository {
  FirebaseGoogleAuthenticationRepository({
    FirebaseAuth? auth,
    GoogleSignIn? google,
  }) : suppliedAuth = auth,
       google = google ?? GoogleSignIn.instance;
  final FirebaseAuth? suppliedAuth;
  FirebaseAuth get auth => suppliedAuth ?? FirebaseAuth.instance;
  final GoogleSignIn google;
  Future<void>? initialization;
  @override
  bool get isSupported =>
      isCaregiverOnlyPlatform ||
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  GoogleAccount? account(User? user) {
    if (user == null) return null;
    for (final provider in user.providerData) {
      if (provider.providerId == 'google.com') {
        return GoogleAccount(
          uid: user.uid,
          email: provider.email ?? user.email,
          displayName: provider.displayName ?? user.displayName,
          photoUrl: provider.photoURL ?? user.photoURL,
        );
      }
    }
    return null;
  }

  @override
  Stream<GoogleAccount?> watchAccount() =>
      isSupported ? auth.userChanges().map(account) : Stream.value(null);

  @override
  Future<GoogleAccount?> signIn() async {
    if (!isSupported) {
      throw UnsupportedError('Google sign-in is unavailable on this platform.');
    }
    if (localFamilyFirebaseEnabled) {
      if (auth.app.options.projectId != localFamilyFirebaseProject) {
        throw StateError('Expected the local Firebase project.');
      }
      return account(
        (await auth.signInWithProvider(GoogleAuthProvider())).user,
      );
    }
    initialization ??= google.initialize(
      clientId: isCaregiverOnlyPlatform
          ? DefaultFirebaseOptions.ios.iosClientId
          : null,
    );
    try {
      await initialization;
    } catch (_) {
      initialization = null;
      rethrow;
    }
    try {
      final selected = await google.authenticate();
      final token = selected.authentication.idToken;
      if (token == null || token.isEmpty) {
        throw StateError('Google sign-in returned no identity token');
      }
      return account(
        (await auth.signInWithCredential(
          GoogleAuthProvider.credential(idToken: token),
        )).user,
      );
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) return null;
      rethrow;
    }
  }

  @override
  Future<void> signOut() async {
    if (!isSupported) return;
    final firebaseAuth = auth;
    if (localFamilyFirebaseEnabled) {
      await firebaseAuth.signOut();
      return;
    }
    final uid = firebaseAuth.currentUser?.uid;
    final firestore = FirebaseFirestore.instanceFor(app: firebaseAuth.app);
    if (uid != null) {
      final devices = FirestoreFamilyPushDevices(
        firestore,
        () => firebaseAuth.currentUser?.uid,
      );
      await devices.withRegistrationPaused(uid, () async {
        final fence = SqliteChatGuardFence();
        try {
          try {
            final installation = await fence.nextRegistration();
            await devices
                .revokeInstallation(
                  uid,
                  installation['installationId'] as String,
                )
                .timeout(const Duration(seconds: 4));
          } finally {
            await fence.close();
          }
        } catch (error) {
          Log.w(
            'FamilyPush',
            'Could not remove device registration (${error.runtimeType})',
          );
        }
        if (firebaseAuth.currentUser?.uid != uid) return;
        try {
          await FamilyPushTokenRetirement.request(
            FirebaseMessaging.instance.deleteToken,
          ).timeout(const Duration(seconds: 4));
        } catch (error) {
          Log.w(
            'FamilyPush',
            'Could not invalidate the FCM token (${error.runtimeType})',
          );
        }
        if (firebaseAuth.currentUser?.uid == uid) await firebaseAuth.signOut();
      });
    } else {
      await firebaseAuth.signOut();
    }
    if (!kIsWeb && initialization != null) await google.signOut();
  }
}
