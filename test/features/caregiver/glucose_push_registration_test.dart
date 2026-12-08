import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_push_devices.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'disable glucose preserves existing chat and decision registration',
    () async {
      final store = _SlotStore();
      final devices = FirestoreFamilyPushDevices(store, () => 'parent');
      const path = 'familyPushDevices/parent/slots/0';
      store.rows[path] = {
        'installationId': 'installation',
        'familyId': 'family',
        'epoch': 'epoch',
        'token': 'synthetic',
        'counter': 3,
        'tokenCounter': 3,
        'chatCounter': 1,
        'decisionCounter': 2,
        'glucoseCounter': 3,
        'chatPush': true,
        'decisionPush': true,
        'glucosePush': true,
        'messageReferencePush': true,
      };
      Future<bool> disable(int counter) => devices.setRegistration(
        channel: FamilyPushChannel.glucose,
        uid: 'parent',
        installationId: 'installation',
        counter: counter,
        token: null,
        enabled: false,
      );

      expect(await disable(2), false);
      expect(store.rows[path]!['glucosePush'], true);
      expect(await disable(4), true);
      expect(store.rows[path], containsPair('glucosePush', false));
      expect(store.rows[path], containsPair('glucoseCounter', 4));
      expect(store.rows[path], containsPair('chatPush', true));
      expect(store.rows[path], containsPair('decisionPush', true));
      expect(store.rows[path], containsPair('messageReferencePush', true));
      expect(store.rows[path], containsPair('token', 'synthetic'));
      expect(store.rows[path], containsPair('epoch', 'epoch'));
    },
  );

  test('disabling a missing installation is already satisfied', () async {
    final store = _SlotStore();
    final devices = FirestoreFamilyPushDevices(store, () => 'parent');
    expect(
      await devices.setRegistration(
        channel: FamilyPushChannel.glucose,
        uid: 'parent',
        installationId: 'installation',
        counter: 1,
        token: null,
        enabled: false,
      ),
      true,
    );
    expect(store.rows, isEmpty);
  });
}

class _SlotStore extends Fake implements FirebaseFirestore {
  final rows = <String, Map<String, dynamic>>{};
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _Slots(path);
  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> handler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) => handler(_SlotTransaction(this));
}

class _Slots extends Fake implements CollectionReference<Map<String, dynamic>> {
  _Slots(this.path);
  @override
  final String path;
  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _SlotRef('${this.path}/$path');
}

class _SlotRef extends Fake implements DocumentReference<Map<String, dynamic>> {
  _SlotRef(this.path);
  @override
  final String path;
}

// ignore: subtype_of_sealed_class
class _SlotSnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _SlotSnapshot(this.reference, this.value);
  @override
  final DocumentReference<T> reference;
  final T? value;
  @override
  bool get exists => value != null;
  @override
  T? data() => value;
}

class _SlotTransaction extends Fake implements Transaction {
  _SlotTransaction(this.store);
  final _SlotStore store;
  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> document,
  ) async => _SlotSnapshot(document, store.rows[document.path] as T?);
  @override
  Transaction set<T>(
    DocumentReference<T> document,
    T data, [
    SetOptions? options,
  ]) {
    store.rows[document.path] = Map<String, dynamic>.from(data as Map);
    return this;
  }
}
