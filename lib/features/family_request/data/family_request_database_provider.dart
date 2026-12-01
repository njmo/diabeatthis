import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../common/family/family_firestore_provider.dart';
import '../domain/family_request_database.dart';
import 'firestore_family_request_database.dart';

final familyRequestDatabaseProvider = Provider<FamilyRequestDatabase?>((ref) {
  final firestore = ref.watch(familyFirestoreProvider);
  return firestore == null ? null : FirestoreFamilyRequestDatabase(firestore);
});
