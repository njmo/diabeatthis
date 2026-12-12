import 'dart:typed_data';

import 'package:diabeatthis/common/ai/ai_service.dart';
import 'package:diabeatthis/common/ai/consent_gated_ai_service.dart';
import 'package:diabeatthis/common/analysis/ai_request_error_message.dart';
import 'package:diabeatthis/common/l10n/generated/app_localizations_pl.dart';
import 'package:diabeatthis/common/privacy/data_consent.dart';
import 'package:diabeatthis/common/privacy/data_consent_dialog.dart';
import 'package:diabeatthis/core/llm/local_llm_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/localized_material_app.dart';

class _RecordingAiService implements AiService {
  final purposes = <AiAnalysisPurpose>[];
  @override
  Future<LocalLlmResponse> analyze(
    LocalLlmRequest request, {
    AiAnalysisPurpose purpose = AiAnalysisPurpose.analysis,
  }) async {
    purposes.add(purpose);
    return const LocalLlmResponse(text: 'ok');
  }

  @override
  Future<Uint8List> generateImage(String prompt) async => Uint8List(0);

  @override
  String modelFor(AiAnalysisPurpose purpose) => 'model';
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const request = LocalLlmRequest(prompt: 'synthetic');

  group('ConsentGatedAiService', () {
    test('blocks health data requests until consent is given', () async {
      final inner = _RecordingAiService();
      var consent = false;
      var asked = 0;
      final service = ConsentGatedAiService(
        inner: inner,
        hasConsent: () async => consent,
        requestConsent: () async {
          asked++;
          return false;
        },
      );

      for (final purpose in [
        AiAnalysisPurpose.analysis,
        AiAnalysisPurpose.photo,
      ]) {
        await expectLater(
          service.analyze(request, purpose: purpose),
          throwsA(isA<AiConsentRequiredException>()),
        );
      }
      expect(asked, 2);
      expect(inner.purposes, isEmpty);

      consent = true;
      await service.analyze(request);
      expect(inner.purposes, [AiAnalysisPurpose.analysis]);
    });

    test('proceeds when the user consents in the prompt', () async {
      final inner = _RecordingAiService();
      final service = ConsentGatedAiService(
        inner: inner,
        hasConsent: () async => false,
        requestConsent: () async => true,
      );
      await service.analyze(request, purpose: AiAnalysisPurpose.photo);
      expect(inner.purposes, [AiAnalysisPurpose.photo]);
    });

    test(
      'ingredient icons are skipped without asking; the connection test is free',
      () async {
        final inner = _RecordingAiService();
        var asked = 0;
        final service = ConsentGatedAiService(
          inner: inner,
          hasConsent: () async => false,
          requestConsent: () async {
            asked++;
            return true;
          },
        );
        await expectLater(
          service.analyze(request, purpose: AiAnalysisPurpose.iconSuggestion),
          throwsA(isA<AiConsentRequiredException>()),
        );
        expect(asked, 0);
        await service.analyze(
          request,
          purpose: AiAnalysisPurpose.connectionTest,
        );
        expect(inner.purposes, [AiAnalysisPurpose.connectionTest]);
        await service.generateImage('jabłko');
        expect(asked, 1);
      },
    );

    test('missing consent has its own error message', () {
      final lang = AppLocalizationsPl();
      expect(
        aiRequestErrorMessage(lang, const AiConsentRequiredException()),
        lang.dataConsentAiRequired,
      );
    });
  });

  group('DataConsentStore', () {
    test('records version and time, and revokes', () async {
      final store = DataConsentStore();
      expect(await store.has(DataConsentScope.cloud), isFalse);
      await store.grant(DataConsentScope.cloud);
      final record = await store.read(DataConsentScope.cloud);
      expect(record!.version, currentDataConsentVersion);
      expect(await store.has(DataConsentScope.cloud), isTrue);
      expect(await store.has(DataConsentScope.ai), isFalse);
      await store.revoke(DataConsentScope.cloud);
      expect(await store.has(DataConsentScope.cloud), isFalse);
    });

    test('consent belongs to the account that gave it', () async {
      var subject = 'parent';
      final store = DataConsentStore(null, () => subject);
      await store.grant(DataConsentScope.cloud);
      expect(await store.has(DataConsentScope.cloud), isTrue);
      subject = 'child';
      expect(await store.has(DataConsentScope.cloud), isFalse);
      expect(
        await store.has(DataConsentScope.cloud, subject: 'parent'),
        isTrue,
      );
    });

    test('an older consent version no longer counts', () async {
      SharedPreferences.setMockInitialValues({
        'data_consent_ai_local_version': currentDataConsentVersion - 1,
        'data_consent_ai_local_granted_at': 1,
      });
      expect(await DataConsentStore().has(DataConsentScope.ai), isFalse);
    });
  });

  testWidgets('consent dialog requires the checkbox and records consent', (
    tester,
  ) async {
    final store = DataConsentStore();
    bool? result;
    await tester.pumpWidget(
      localizedMaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await ensureDataConsent(
              context,
              DataConsentScope.cloud,
              store: store,
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.text('Zgoda na dane o zdrowiu'), findsOneWidget);
    final accept = find.byKey(const ValueKey('data-consent-accept'));
    expect(tester.widget<FilledButton>(accept).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('data-consent-checkbox')));
    await tester.pump();
    await tester.tap(accept);
    await tester.pumpAndSettle();

    expect(result, isTrue);
    expect(await store.has(DataConsentScope.cloud), isTrue);

    // Already given: no second dialog.
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Zgoda na dane o zdrowiu'), findsNothing);
    expect(result, isTrue);
  });

  testWidgets('cancelling the dialog records nothing', (tester) async {
    final store = DataConsentStore();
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
    await tester.tap(find.text('Anuluj'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
    expect(await store.has(DataConsentScope.ai), isFalse);
  });
}
