import 'package:clock/clock.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/privacy/consent_events.dart';
import 'package:diabeatthis/common/privacy/consent_record_sync.dart';
import 'package:diabeatthis/common/privacy/data_consent.dart';
import 'package:diabeatthis/common/privacy/data_consent_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('grant, withdraw and grant again keep every entry', () async {
    final store = DataConsentStore(null, () => 'parent');
    var now = DateTime(2026, 12, 1, 10);
    Future<void> at(DateTime time, Future<void> Function() action) =>
        withClock(Clock.fixed(time), action);
    await at(now, () => store.grant(DataConsentScope.ai));
    now = now.add(const Duration(hours: 1));
    await at(now, () => store.revoke(DataConsentScope.ai));
    now = now.add(const Duration(hours: 1));
    await at(now, () => store.grant(DataConsentScope.ai));

    final events = await store.events.read('parent');
    expect(events.map((e) => e.action), [
      ConsentAction.granted,
      ConsentAction.withdrawn,
      ConsentAction.granted,
    ]);
    expect(events.map((e) => e.at.hour), [10, 11, 12]);
    expect(await store.has(DataConsentScope.ai), isTrue);
  });

  test('a withdrawal from another phone stops processing here', () async {
    final store = DataConsentStore(null, () => 'parent');
    await withClock(
      Clock.fixed(DateTime(2026, 12, 1, 10)),
      () => store.grant(DataConsentScope.family),
    );
    await store.events.merge('parent', [
      ConsentEvent(
        kind: 'family',
        action: ConsentAction.withdrawn,
        version: 1,
        at: DateTime(2026, 12, 1, 11),
        revision: 2,
      ),
    ]);
    expect(await store.applyHistory('parent'), isTrue);
    expect(await store.has(DataConsentScope.family), isFalse);
    // Applying again changes nothing.
    expect(await store.applyHistory('parent'), isFalse);
  });

  test('an older remote entry does not undo a newer local decision', () async {
    final store = DataConsentStore(null, () => 'parent');
    await withClock(
      Clock.fixed(DateTime(2026, 12, 1, 12)),
      () => store.grant(DataConsentScope.backup),
    );
    await store.events.merge('parent', [
      ConsentEvent(
        kind: 'backup',
        action: ConsentAction.withdrawn,
        version: 1,
        at: DateTime(2026, 12, 1, 9),
      ),
    ]);
    expect(await store.applyHistory('parent'), isFalse);
    expect(await store.has(DataConsentScope.backup), isTrue);
  });

  test(
    'an older grant cannot undo a withdrawal saved by an older app',
    () async {
      SharedPreferences.setMockInitialValues({
        'data_consent_ai_parent_granted_at': 1000,
        'data_consent_ai_parent_last_version': 1,
        'data_consent_ai_parent_withdrawn_at': 3000,
      });
      final store = DataConsentStore(null, () => 'parent');
      await store.events.add(
        'parent',
        ConsentEvent(
          kind: 'ai',
          action: ConsentAction.granted,
          version: 1,
          at: DateTime.fromMillisecondsSinceEpoch(2000),
        ),
      );
      expect(await store.applyHistory('parent'), isFalse);
      expect(await store.has(DataConsentScope.ai), isFalse);
    },
  );

  test(
    'an old phone retains a withdrawal despite an earlier local clock',
    () async {
      SharedPreferences.setMockInitialValues({
        'data_consent_backup_parent_granted_at': 3000,
        'data_consent_backup_parent_last_version': 1,
        'data_consent_backup_parent_withdrawn_at': 2000,
        'consent_events_parent': [
          'backup|granted|1|3000',
          'backup|withdrawn|1|2000',
        ],
      });
      final store = DataConsentStore(null, () => 'parent');
      expect(
        await store.isWithdrawn(DataConsentScope.backup, 'parent'),
        isTrue,
      );
      expect(await store.applyHistory('parent'), isFalse);
      expect(await store.has(DataConsentScope.backup), isFalse);
    },
  );

  test(
    'sync applies a known withdrawal and retries stopping sharing',
    () async {
      final store = DataConsentStore(null, () => 'parent');
      await withClock(
        Clock.fixed(DateTime(2026, 12, 1, 10)),
        () => store.grant(DataConsentScope.family),
      );
      await store.events.add(
        'parent',
        ConsentEvent(
          kind: 'family',
          action: ConsentAction.withdrawn,
          version: 1,
          at: DateTime(2026, 12, 1, 11),
          revision: 2,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('consent_events_synced_parent', [
        for (final event in await store.events.read('parent')) event.id,
      ]);

      var closures = 0;
      ConsentRecordSync sync() => ConsentRecordSync(
        firestore: _KnownEventsFirestore(),
        uid: 'parent',
        currentUid: () => 'parent',
        store: store,
        onFamilyWithdrawn: () async {
          if (++closures == 1) throw StateError('interrupted sharing cleanup');
        },
      );
      await expectLater(sync().sync(), throwsStateError);
      expect(await store.has(DataConsentScope.family), isFalse);
      await sync().sync();
      expect(closures, 2);
    },
  );

  test('a grant from another phone counts here too', () async {
    final store = DataConsentStore(null, () => 'parent');
    await store.events.merge('parent', [
      ConsentEvent(
        kind: 'icons',
        action: ConsentAction.granted,
        version: currentDataConsentVersion,
        at: DateTime(2026, 12, 1, 9),
      ),
    ]);
    expect(await store.applyHistory('parent'), isTrue);
    expect(await store.has(DataConsentScope.icons), isTrue);
  });

  test(
    'withdrawal and regrant follow observed order despite clock skew',
    () async {
      final phone = DataConsentStore(null, () => 'parent');
      final fastGrant = ConsentEvent(
        kind: 'backup',
        action: ConsentAction.granted,
        version: currentDataConsentVersion,
        at: DateTime.utc(2026, 12, 12, 10, 10),
        revision: 1,
      );
      await phone.events.add('parent', fastGrant);
      await phone.applyHistory('parent');
      expect(await phone.has(DataConsentScope.backup), isTrue);
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 10, 1)),
        () => phone.revoke(DataConsentScope.backup),
      );
      expect(await phone.applyHistory('parent'), isFalse);
      expect(await phone.has(DataConsentScope.backup), isFalse);

      final withdrawn = (await phone.events.read(
        'parent',
      )).singleWhere((event) => event.action == ConsentAction.withdrawn);
      expect(withdrawn.revision, 2);
      expect(withdrawn.at.isBefore(fastGrant.at), isTrue);
      await phone.events.merge('fresh-device', [
        withdrawn,
        fastGrant,
        ConsentEvent(
          kind: 'backup',
          action: ConsentAction.granted,
          version: currentDataConsentVersion,
          at: DateTime.utc(2026, 12, 12, 10, 11),
          revision: 2,
        ),
      ]);
      await phone.applyHistory('fresh-device');
      expect(
        await phone.has(DataConsentScope.backup, subject: 'fresh-device'),
        isFalse,
      );
      await withClock(
        Clock.fixed(DateTime.utc(2026, 12, 12, 10, 2)),
        () => phone.grant(DataConsentScope.backup, subject: 'fresh-device'),
      );
      await phone.events.merge(
        'parent',
        await phone.events.read('fresh-device'),
      );
      await phone.applyHistory('parent');
      expect(await phone.has(DataConsentScope.backup), isTrue);
    },
  );

  testWidgets('an answer given after the account changed is not recorded', (
    tester,
  ) async {
    var subject = 'parent';
    final store = DataConsentStore(null, () => subject);
    bool? result;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await ensureDataConsent(
              context,
              DataConsentScope.ai,
              store: store,
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    subject = 'other';
    final checkbox = find.byKey(const ValueKey('data-consent-checkbox'));
    await tester.ensureVisible(checkbox);
    await tester.tap(checkbox);
    await tester.pump();
    final accept = find.byKey(const ValueKey('data-consent-accept'));
    await tester.ensureVisible(accept);
    await tester.tap(accept);
    await tester.pumpAndSettle();

    expect(result, isFalse);
    expect(await store.has(DataConsentScope.ai, subject: 'parent'), isFalse);
    expect(await store.has(DataConsentScope.ai, subject: 'other'), isFalse);
  });
}

class _KnownEventsFirestore extends Fake implements FirebaseFirestore {
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _KnownEventsCollection();
}

// ignore: subtype_of_sealed_class
class _KnownEventsCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _KnownEventsSnapshot();
}

class _KnownEventsSnapshot extends Fake
    implements QuerySnapshot<Map<String, dynamic>> {
  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => [];
}
