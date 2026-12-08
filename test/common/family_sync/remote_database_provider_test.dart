import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/core/data_sources/firestore/firestore_provider.dart';
import 'package:diabeatthis/core/firebase/family_mirror_firebase_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Firestore extends Fake implements FirebaseFirestore {}

void main() {
  test(
    'typed Firestore is restricted to the selected project and endpoint',
    () {
      const epoch = '0123456789abcdef0123456789abcdef';
      bool allows({
        String project = 'family-cutover-test',
        String selected = '',
        String token = epoch,
        String? host,
        bool? ssl,
      }) => allowsTypedFamilyFirestore(
        projectId: project,
        publisherEpoch: token,
        cutoverProject: selected,
        host: host,
        sslEnabled: ssl,
      );
      expect(allows(), isFalse);
      expect(allows(selected: 'family-cutover-test'), isTrue);
      expect(allows(selected: 'other-project'), isFalse);
      expect(
        allows(selected: 'family-cutover-test', token: 'invalid'),
        isFalse,
      );
      expect(allows(selected: 'family-cutover-test', ssl: false), isFalse);
      expect(
        allows(selected: 'family-cutover-test', host: 'localhost:8087'),
        isFalse,
      );
      expect(allows(project: 'demo-family', selected: 'demo-family'), isFalse);
    },
  );
  test('the default configured transport never accepts demo endpoints', () {
    expect(
      allowsConfiguredFamilyFirestore(
        projectId: 'demo-diabeatthis-family',
        cutoverProject: 'demo-diabeatthis-family',
        publisherEpoch: '0123456789abcdef0123456789abcdef',
        host: '10.0.2.2:8087',
        sslEnabled: false,
      ),
      isFalse,
    );
  });
  test('the configured remote is shared and scoped to its configuration', () {
    final firestore = _Firestore();
    final container = ProviderContainer(
      overrides: [firestoreProvider.overrideWithValue(firestore)],
    );
    addTearDown(container.dispose);
    const config = (
      backend: RemoteDatabaseBackend.firestore,
      publisherEpoch: 'first',
    );
    const changed = (
      backend: RemoteDatabaseBackend.firestore,
      publisherEpoch: 'second',
    );
    final remote = container.read(remoteDatabaseProvider(config))!;
    expect(remote.firestore, same(firestore));
    expect(remote.caregiverWrites.firestore, same(firestore));
    expect(container.read(remoteDatabaseProvider(config)), same(remote));
    expect(
      container.read(remoteDatabaseProvider(changed))?.publisherEpoch,
      'second',
    );
    expect(
      container.read(remoteDatabaseProvider(changed)),
      isNot(same(remote)),
    );
  });
}
