import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Firestore extends Fake implements FirebaseFirestore {}

void main() {
  for (final mode in ApplicationDeviceMode.values) {
    test('selects the Firestore adapter for ${mode.name}', () async {
      final local = _Firestore();
      final remote = _Firestore();
      final container = ProviderContainer(
        overrides: [
          applicationDeviceModeProvider.overrideWith((ref) async => mode),
          familyChatLocalDatabaseProvider.overrideWithValue(local),
          familyChatRemoteDatabaseProvider.overrideWithValue(remote),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(familyChatDatabaseProvider), isNull);
      await container.read(applicationDeviceModeProvider.future);
      expect(
        container.read(familyChatDatabaseProvider),
        same(mode == ApplicationDeviceMode.caregiver ? local : remote),
      );
    });
  }
}
