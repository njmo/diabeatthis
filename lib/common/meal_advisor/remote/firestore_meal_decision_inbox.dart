import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/family_request/data/family_decision_sdk_gateway.dart';
import '../../app_mode/application_device_mode.dart';
import '../../auth/google_authentication_providers.dart';
import '../../family/family_firestore_provider.dart';
import '../../family_sync/active_child_device_guard.dart';

abstract interface class MealDecisionInboxReader {
  Future<Map<String, dynamic>> read(String uid);
}

final familyDecisionSdkGatewayProvider = Provider<FamilyDecisionSdkGateway?>((
  ref,
) {
  final firestore = ref.watch(familyFirestoreProvider);
  if (firestore == null) return null;
  return FamilyDecisionSdkGateway(
    firestore,
    () =>
        ref.mounted ? ref.read(googleAccountProvider).asData?.value?.uid : null,
    deviceAdmission: ref.watch(familyDeviceAdmissionProvider),
  );
});

final mealDecisionInboxReaderProvider = Provider<MealDecisionInboxReader>((
  ref,
) {
  final gateway = ref.watch(familyDecisionSdkGatewayProvider);
  if (gateway == null) throw StateError('Family Firestore is unavailable');
  return FirestoreMealDecisionInbox(
    gateway,
    child:
        ref.watch(applicationDeviceModeProvider).asData?.value ==
        ApplicationDeviceMode.patient,
  );
});

class FirestoreMealDecisionInbox implements MealDecisionInboxReader {
  const FirestoreMealDecisionInbox(this.sdk, {required this.child});

  final FamilyDecisionSdkGateway sdk;
  final bool child;

  @override
  Future<Map<String, dynamic>> read(String uid) async {
    final scope = await sdk.scope(uid);
    if (scope == null) return {'requests': <Object>[]};
    final rows = await sdk.database
        .decisionInbox(scope.familyId, member: scope.member, child: child)
        .get(const GetOptions(source: Source.server));
    if (sdk.currentUid() != uid) throw StateError('Family account changed');
    return {
      'requests': sdk.database
          .decodeDecisionInbox(scope.familyId, rows)
          .map(sdk.project)
          .toList(),
    };
  }
}
