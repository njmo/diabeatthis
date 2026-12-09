import 'dart:async';

import 'package:diabeatthis/common/app_mode/application_device_mode.dart';
import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/family/family_pairing_member.dart';
import 'package:diabeatthis/common/family/family_providers.dart';
import 'package:diabeatthis/common/family/family_status.dart';
import 'package:diabeatthis/common/family_sync/presentation/family_sync_page.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';

class GuardedSyncTestPage extends FamilySyncPage {
  const GuardedSyncTestPage({super.key});
  @override
  FamilySyncPageState createState() => GuardedSyncTestPageState();
}

class GuardedSyncTestPageState extends FamilySyncPageState {
  @override
  void start() {}
  @override
  void initState() {
    listeningUid = 'child';
    loadedUid = 'child';
    enabled = true;
    super.initState();
  }
}

class PendingRestorePage extends GuardedSyncTestPage {
  const PendingRestorePage({super.key});
  @override
  FamilySyncPageState createState() => PendingRestorePageState();
}

class PendingRestorePageState extends GuardedSyncTestPageState {
  @override
  void initState() {
    transferPending = true;
    conflictState = 'foreign_source';
    typedTransport = true;
    super.initState();
  }
}

void main() {
  testWidgets(
    'pending installed transfer exposes only recovery, not reset or OFF',
    (tester) async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            googleAccountProvider.overrideWith(
              (_) => Stream.value(const GoogleAccount(uid: 'child')),
            ),
            applicationDeviceModeProvider.overrideWith(
              (_) async => ApplicationDeviceMode.patient,
            ),
            secureFamilyStatusProvider.overrideWith(
              (_, __) => Stream.value(const FamilyStatus()),
            ),
          ],
          child: localizedMaterialApp(home: const PendingRestorePage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('family-sync-transfer-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('family-sync-not-now-button')),
        findsNothing,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      expect(
        find.byType(OutlinedButton),
        findsOneWidget,
      ); // sync status, not reset
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'sync cannot be disabled on loading paired or failed family status; stale actions recheck',
    (tester) async {
      final statuses = StreamController<FamilyStatus>.broadcast();
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.runAsync(
        () => db.customStatement(
          "UPDATE family_sync_identity SET enabled=1, owner_uid='child'",
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            googleAccountProvider.overrideWith(
              (ref) => Stream.value(const GoogleAccount(uid: 'child')),
            ),
            applicationDeviceModeProvider.overrideWith(
              (ref) async => ApplicationDeviceMode.patient,
            ),
            secureFamilyStatusProvider.overrideWith(
              (ref, uid) => statuses.stream,
            ),
            databaseProvider.overrideWithValue(db),
          ],
          child: localizedMaterialApp(home: const GuardedSyncTestPage()),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      statuses.add(const FamilyStatus());
      await tester.pumpAndSettle();
      final oldToggle = tester
          .widget<SwitchListTile>(find.byType(SwitchListTile))
          .onChanged!;
      statuses.add(
        const FamilyStatus(
          members: [
            FamilyPairingMember(
              id: 'parent',
              displayName: 'Parent',
              role: FamilyMemberRole.caregiver,
              invitationId: 'invite',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      oldToggle(false);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final identity = await tester.runAsync(
        () => db
            .customSelect('SELECT enabled FROM family_sync_identity')
            .getSingle(),
      );
      expect(identity?.read<int>('enabled'), 1);
      statuses.addError(StateError('Offline'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(statuses.close);
    },
  );
}
