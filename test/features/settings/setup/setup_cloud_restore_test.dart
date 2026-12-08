import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/family_sync/solo_mirror_snapshot.dart';
import 'package:diabeatthis/common/setup/domain/setup_feature.dart';
import 'package:diabeatthis/common/setup/domain/setup_step.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_option_availability.dart';
import 'package:diabeatthis/features/settings/data/account_cloud_settings.dart';
import 'package:diabeatthis/features/settings/data/account_cloud_sync_settings.dart';
import 'package:diabeatthis/core/data_sources/config/data_source_config.dart';
import 'package:diabeatthis/features/settings/presentation/setup/setup_cloud_restore.dart';
import 'package:diabeatthis/features/settings/presentation/setup/setup_wizard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/localized_material_app.dart';
import '../../../helpers/regression/setup_live_services.dart';
import 'setup_account_choice_test.dart' show accountChoiceDraft;

void main() {
  final offer = SetupCloudRestoreOffer(
    hasMirror: true,
    localRecordCount: 2,
    settings: AccountCloudSettings(
      language: AccountCloudLanguage.pl,
      theme: AccountCloudTheme.system,
      residenceCountry: 'PL',
    ),
  );

  Future<void> openCloudStep(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Zaloguj przez Google'));
    await tester.tap(find.text('Zaloguj przez Google'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dalej'));
    await tester.pumpAndSettle();
  }

  for (final blockedOffer in [
    const SetupCloudRestoreOffer(
      hasMirror: true,
      localRecordCount: 3,
      remoteRecordCount: 0,
    ),
  ]) {
    testWidgets(
      'blocked restore does not replace local data (remoteTransferInProgress: ${blockedOffer.remoteTransferInProgress})',
      (tester) async {
        final auth = SetupGoogleAuthenticationTestRepository()
          ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
        addTearDown(auth.dispose);
        var calls = 0;
        await tester.pumpWidget(
          localizedMaterialApp(
            home: SetupWizard(
              initialState: accountChoiceDraft(),
              availability: const DataSourceOptionAvailability.none(),
              authentication: auth,
              inspectCloudRestore: (_) async => blockedOffer,
              restoreCloud: (_, _, _) async {
                calls++;
                return const SetupCloudRestoreResult();
              },
            ),
          ),
        );
        await openCloudStep(tester);
        final restore = find.byKey(const ValueKey('setup-cloud-restore'));
        expect(tester.widget<FilledButton>(restore).onPressed, isNull);
        expect(
          find.text(
            'Kopia chmurowa jest pusta. Nie można nią zastąpić istniejącej historii lokalnej.',
          ),
          findsOneWidget,
        );
        expect(calls, 0);
      },
    );
  }

  testWidgets(
    'abandoned remote transfer can be recovered only after confirmation',
    (tester) async {
      final auth = SetupGoogleAuthenticationTestRepository()
        ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
      addTearDown(auth.dispose);
      var calls = 0;
      await tester.pumpWidget(
        localizedMaterialApp(
          home: SetupWizard(
            initialState: accountChoiceDraft(),
            availability: const DataSourceOptionAvailability.none(),
            authentication: auth,
            inspectCloudRestore: (_) async => const SetupCloudRestoreOffer(
              hasMirror: true,
              localRecordCount: 0,
              remoteRecordCount: 1,
              remoteTransferInProgress: true,
            ),
            restoreCloud: (_, _, _) async {
              calls++;
              return const SetupCloudRestoreResult(restoredMirror: true);
            },
          ),
        ),
      );
      await openCloudStep(tester);
      final restore = find.byKey(const ValueKey('setup-cloud-restore'));
      await tester.ensureVisible(restore);
      expect(tester.widget<FilledButton>(restore).onPressed, isNotNull);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(calls, 0);
      final confirm = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      );
      expect(confirm, findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(calls, 1);
    },
  );

  testWidgets(
    'cloud source preferences prefill a draft without importing a token',
    (tester) async {
      final auth = SetupGoogleAuthenticationTestRepository()
        ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
      addTearDown(auth.dispose);
      final draft = accountChoiceDraft()..nightscoutToken = 'old-local-token';
      await tester.pumpWidget(
        localizedMaterialApp(
          home: SetupWizard(
            initialState: draft,
            availability: const DataSourceOptionAvailability.none(),
            authentication: auth,
            inspectCloudRestore: (_) async => const SetupCloudRestoreOffer(
              hasMirror: false,
              localRecordCount: 0,
              synchronization: AccountCloudSyncSettings(
                nightscoutUrl: 'https://nightscout.example.test',
                config: DataSourceConfig(
                  bgSource: BgSource.xdrip,
                  treatmentsSource: TreatmentsSource.aaps,
                  pumpStatusSource: PumpStatusSource.aaps,
                  historySource: HistorySource.localOnMobile,
                  mirrorToLocal: true,
                ),
              ),
            ),
            restoreCloud: (_, _, _) async => const SetupCloudRestoreResult(),
          ),
        ),
      );
      await openCloudStep(tester);
      final restore = find.byKey(const ValueKey('setup-cloud-restore'));
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(draft.nightscoutUrl, 'https://nightscout.example.test');
      expect(draft.nightscoutToken, isEmpty);
      expect(draft.config.bgSource, BgSource.cloud); // external app absent
      expect(draft.config.historySource, HistorySource.localOnMobile);
      expect(draft.config.mirrorToLocal, isTrue);
      expect(draft.nightscoutVerification, isNull);
    },
  );

  testWidgets(
    'solo backup restore confirms local replacement without family takeover',
    (tester) async {
      final auth = SetupGoogleAuthenticationTestRepository()
        ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
      addTearDown(auth.dispose);
      final draft = accountChoiceDraft();
      final head = SoloMirrorHead(
        generationId: 'a' * 32,
        recordCount: 1,
        digest: 'b' * 64,
      );
      var restored = 0;
      await tester.pumpWidget(
        localizedMaterialApp(
          home: SetupWizard(
            initialState: draft,
            availability: const DataSourceOptionAvailability.none(),
            authentication: auth,
            inspectCloudRestore: (_) async => SetupCloudRestoreOffer(
              hasMirror: false,
              localRecordCount: 2,
              soloHead: head,
            ),
            restoreCloud: (_, offer, allowReplace) async {
              expect(offer.soloHead, same(head));
              expect(allowReplace, isTrue);
              restored++;
              return const SetupCloudRestoreResult(restoredSolo: true);
            },
          ),
        ),
      );
      await openCloudStep(tester);
      final restore = find.byKey(const ValueKey('setup-cloud-restore'));
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(restored, 0);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(restored, 1);
      expect(draft.cloudRestoredChildUid, 'child');
      auth.accounts.add(
        const GoogleAccount(uid: 'other', displayName: 'Other'),
      );
      await tester.pumpAndSettle();
      expect(draft.cloudRestoredChildUid, 'child');
      expect(draft.currentStep, SetupStep.start);
      await tester.tap(find.text('Dalej'));
      await tester.pumpAndSettle();
      expect(draft.currentStep, SetupStep.start);
      auth.accounts.add(const GoogleAccount(uid: 'child', displayName: 'Test'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dalej'));
      await tester.pumpAndSettle();
      expect(draft.currentStep, SetupStep.role);
    },
  );

  testWidgets('cloud offer is skipped when no backup exists', (tester) async {
    final auth = SetupGoogleAuthenticationTestRepository()
      ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
    addTearDown(auth.dispose);
    final draft = accountChoiceDraft();
    await tester.pumpWidget(
      localizedMaterialApp(
        home: SetupWizard(
          initialState: draft,
          availability: const DataSourceOptionAvailability.none(),
          authentication: auth,
          inspectCloudRestore: (_) async => null,
          restoreCloud: (_, _, _) async => throw StateError('not invoked'),
        ),
      ),
    );
    await openCloudStep(tester);
    expect(draft.currentStep, SetupStep.role);
    expect(find.byKey(const ValueKey('setup-cloud-restore')), findsNothing);
  });

  testWidgets('manual setup leaves cloud untouched', (tester) async {
    final auth = SetupGoogleAuthenticationTestRepository()
      ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
    addTearDown(auth.dispose);
    final draft = accountChoiceDraft();
    var restores = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: SetupWizard(
          initialState: draft,
          availability: const DataSourceOptionAvailability.none(),
          authentication: auth,
          inspectCloudRestore: (_) async => offer,
          restoreCloud: (_, _, _) async {
            restores++;
            return const SetupCloudRestoreResult();
          },
        ),
      ),
    );
    await openCloudStep(tester);
    expect(find.text('Znaleziono dane konta'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('setup-cloud-manual')),
    );
    await tester.tap(find.byKey(const ValueKey('setup-cloud-manual')));
    await tester.pumpAndSettle();
    expect(restores, 0);
    expect(draft.cloudManualSetup, true);
    expect(draft.currentStep, SetupStep.role);
  });

  testWidgets('reset starts new copy only after explicit confirmation', (
    tester,
  ) async {
    final auth = SetupGoogleAuthenticationTestRepository()
      ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
    addTearDown(auth.dispose);
    final draft = accountChoiceDraft();
    var resets = 0;
    const source = '0123456789abcdef0123456789abcdef';
    await tester.pumpWidget(
      localizedMaterialApp(
        home: SetupWizard(
          initialState: draft,
          availability: const DataSourceOptionAvailability.none(),
          authentication: auth,
          inspectCloudRestore: (_) async => const SetupCloudRestoreOffer(
            hasMirror: true,
            localRecordCount: 2,
            remoteSourceId: source,
          ),
          restoreCloud: (_, _, _) async =>
              throw StateError('restore not requested'),
          resetCloud: (uid, offer) async {
            expect(uid, 'child');
            expect(offer.remoteSourceId, source);
            resets++;
            return const SetupCloudRestoreResult(
              restoredMirror: true,
              sharingEnabled: false,
            );
          },
        ),
      ),
    );
    await openCloudStep(tester);
    final reset = find.byKey(const ValueKey('setup-cloud-reset'));
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(resets, 0);
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Rozpocznij z nową kopią'),
          )
          .last,
    );
    await tester.pumpAndSettle();
    expect(resets, 1);
    expect(draft.currentStep, SetupStep.role);
    expect(draft.cloudRestoredChildUid, 'child');
    expect(draft.shareData, false);
  });

  testWidgets('restore requires confirmation and preserves disabled sharing', (
    tester,
  ) async {
    final auth = SetupGoogleAuthenticationTestRepository()
      ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
    addTearDown(auth.dispose);
    final draft = accountChoiceDraft();
    var restores = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: SetupWizard(
          initialState: draft,
          availability: const DataSourceOptionAvailability.none(),
          authentication: auth,
          inspectCloudRestore: (_) async => offer,
          restoreCloud: (uid, _, replace) async {
            expect(uid, 'child');
            expect(replace, true);
            restores++;
            return const SetupCloudRestoreResult(
              restoredMirror: true,
              sharingEnabled: false,
            );
          },
        ),
      ),
    );
    await openCloudStep(tester);
    final restore = find.byKey(const ValueKey('setup-cloud-restore'));
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(restores, 0);
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Przywróć z chmury'),
          )
          .last,
    );
    await tester.pumpAndSettle();
    expect(restores, 1);
    expect(draft.currentStep, SetupStep.role);
    expect(draft.cloudRestoredChildUid, 'child');
    expect(draft.shareData, false);
    expect(draft.mode, SetupDeviceMode.patient);
  });
  testWidgets('failed restore refreshes local data confirmation before retry', (
    tester,
  ) async {
    final auth = SetupGoogleAuthenticationTestRepository()
      ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
    addTearDown(auth.dispose);
    var checks = 0;
    var restores = 0;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: SetupWizard(
          initialState: accountChoiceDraft(),
          availability: const DataSourceOptionAvailability.none(),
          authentication: auth,
          inspectCloudRestore: (_) async {
            final pending = checks++ > 0;
            return SetupCloudRestoreOffer(
              hasMirror: true,
              localRecordCount: pending ? 2 : 0,
              transferPending: pending,
              intentPending: pending,
            );
          },
          restoreCloud: (_, _, replace) async {
            restores++;
            if (restores == 1) {
              expect(replace, false);
              throw StateError('failed');
            }
            expect(replace, true);
            return const SetupCloudRestoreResult(restoredMirror: true);
          },
        ),
      ),
    );
    await openCloudStep(tester);
    Future<void> tapRestore() async {
      final button = find.byKey(const ValueKey('setup-cloud-restore'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    Future<void> confirm() async {
      await tester.tap(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Przywróć z chmury'),
            )
            .last,
      );
      await tester.pumpAndSettle();
    }

    await tapRestore();
    await confirm();
    expect(checks, 2);
    await tapRestore();
    expect(restores, 1);
    expect(find.byType(AlertDialog), findsOneWidget);
    await confirm();
    expect(restores, 2);
  });
  testWidgets(
    'failed finish refreshes offer and resumes without replacing data',
    (tester) async {
      final auth = SetupGoogleAuthenticationTestRepository()
        ..result = const GoogleAccount(uid: 'child', displayName: 'Test');
      addTearDown(auth.dispose);
      var checks = 0;
      var attempts = 0;
      await tester.pumpWidget(
        localizedMaterialApp(
          home: SetupWizard(
            initialState: accountChoiceDraft(),
            availability: const DataSourceOptionAvailability.none(),
            authentication: auth,
            inspectCloudRestore: (_) async => SetupCloudRestoreOffer(
              hasMirror: true,
              localRecordCount: 0,
              transferPending: checks++ > 0,
            ),
            restoreCloud: (_, offer, replace) async {
              expect(replace, false);
              attempts++;
              if (attempts == 1) throw StateError('finish failed');
              expect(offer.transferPending, true);
              return const SetupCloudRestoreResult(restoredMirror: true);
            },
          ),
        ),
      );
      await openCloudStep(tester);
      final button = find.byKey(const ValueKey('setup-cloud-restore'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Przywróć z chmury'),
            )
            .last,
      );
      await tester.pumpAndSettle();
      expect(checks, 2);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
