import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/services.dart';

import '../../core/drift/database_impl.dart';

const familyMirrorSyncRequest = 'family-mirror-sync';
const familyMirrorCancelRequest = 'family-mirror-cancel';
const familyMirrorAppOpenedRequest = 'family-mirror-app-opened';

/// Wake the publisher. Typed changes are already durable in their own queue.
Future<void> requestFamilyMirrorSync(
  DatabaseImpl db, {
  bool cancelPendingRun = false,
}) async {
  db.notifyUpdates({const TableUpdate('family_sync_identity')});
  try {
    // Android's handler does not return a result. Never await it on the import
    // path; bound its lifetime and consume asynchronous platform failures.
    unawaited(
      const MethodChannel('flutter_foreground_task/methods')
          .invokeMethod<void>(
            'sendData',
            cancelPendingRun
                ? familyMirrorCancelRequest
                : familyMirrorSyncRequest,
          )
          .timeout(const Duration(seconds: 1))
          .catchError((Object error) {}),
    );
  } catch (_) {
    // The publisher can still find durable changes when it next runs.
  }
}

/// Tell the service that the user opened the app: the family mirror retries
/// at once instead of waiting for its backoff or the next AAPS data.
void requestFamilyMirrorAppOpened() {
  try {
    unawaited(
      const MethodChannel('flutter_foreground_task/methods')
          .invokeMethod<void>('sendData', familyMirrorAppOpenedRequest)
          .timeout(const Duration(seconds: 1))
          .catchError((Object error) {}),
    );
  } catch (_) {
    // The service also retries on its own schedule.
  }
}
