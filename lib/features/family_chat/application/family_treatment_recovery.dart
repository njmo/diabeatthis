import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../common/auth/google_authentication_providers.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../../family_request/data/family_request_database_provider.dart';
import '../../low_treatment/data/repositories/family_treatment_journal.dart';
import 'use_cases/confirm_family_treatment.dart';

/// This lane finalizes only already committed clinical records. It deliberately
/// survives chat OFF/unlink and never claims or saves an unapplied intention.
final familyTreatmentRecoveryProvider = Provider<void>((ref) {
  if (kIsWeb || Firebase.apps.isEmpty) return;
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  if (uid == null) return;
  final requestDatabase = ref.watch(familyRequestDatabaseProvider);
  final journal = FamilyTreatmentJournal(ref.watch(databaseProvider));
  var disposed = false, running = false;
  bool current() => !disposed && FirebaseAuth.instance.currentUser?.uid == uid;
  Future<void> recover() async {
    if (!current() || running) return;
    running = true;
    try {
      await recoverFamilyTreatmentAcknowledgements(
        journal: journal,
        requestDatabase: requestDatabase,
        currentUid: () => current() ? uid : null,
      );
    } catch (_) {
      // Database/auth initialization can race startup; retry on resume/timer.
    } finally {
      running = false;
    }
  }

  Timer? timer;
  void startTimer() {
    if (disposed || timer != null) return;
    timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(recover());
      }
    });
  }

  void stopTimer() {
    timer?.cancel();
    timer = null;
  }

  final lifecycle = AppLifecycleListener(
    onResume: () {
      startTimer();
      unawaited(recover());
    },
    onInactive: stopTimer,
    onHide: stopTimer,
    onPause: stopTimer,
  );
  if (WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    startTimer();
  }
  ref.onDispose(() {
    disposed = true;
    stopTimer();
    lifecycle.dispose();
  });
  scheduleMicrotask(() => unawaited(recover()));
});
