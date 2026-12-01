import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../common/family/family_firestore_provider.dart';

final familyChatLocalDatabaseProvider = familyLocalFirestoreProvider;
final familyChatRemoteDatabaseProvider = familyRemoteFirestoreProvider;

final familyChatDatabaseProvider = Provider<FirebaseFirestore?>(
  (ref) => ref.watch(familyFirestoreProvider),
);
