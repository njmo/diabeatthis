import 'dart:typed_data';

import '../../core/llm/local_llm_client.dart';
import '../privacy/data_consent.dart';
import 'ai_service.dart';

/// Thrown when health data would be sent to an AI provider without consent.
class AiConsentRequiredException extends LlmRequestException {
  const AiConsentRequiredException()
    : super(
        failure: LlmRequestFailure.unavailable,
        message: 'AI data consent has not been given.',
      );
}

/// Blocks AI requests until the user has consented. Feature requests (meal,
/// day, photo, icon image) may ask interactively through [requestConsent];
/// automatic ingredient classification never asks and is skipped instead.
/// Only the connection test, which sends no user data, is not gated.
class ConsentGatedAiService implements AiService {
  ConsentGatedAiService({
    required AiService inner,
    required Future<bool> Function() hasConsent,
    Future<bool> Function()? requestConsent,
  }) : _inner = inner,
       _hasConsent = hasConsent,
       _requestConsent = requestConsent;

  final AiService _inner;
  final Future<bool> Function() _hasConsent;
  final Future<bool> Function()? _requestConsent;

  static bool needsConsent(AiAnalysisPurpose purpose) =>
      purpose != AiAnalysisPurpose.connectionTest;

  static bool mayAsk(AiAnalysisPurpose purpose) => switch (purpose) {
    AiAnalysisPurpose.analysis || AiAnalysisPurpose.photo => true,
    AiAnalysisPurpose.iconSuggestion ||
    AiAnalysisPurpose.connectionTest => false,
  };

  Future<void> _ensure({required bool ask}) async {
    if (await _hasConsent()) return;
    if (ask && (await _requestConsent?.call() ?? false)) return;
    throw const AiConsentRequiredException();
  }

  @override
  Future<LocalLlmResponse> analyze(
    LocalLlmRequest request, {
    AiAnalysisPurpose purpose = AiAnalysisPurpose.analysis,
  }) async {
    if (needsConsent(purpose)) await _ensure(ask: mayAsk(purpose));
    return _inner.analyze(request, purpose: purpose);
  }

  @override
  String modelFor(AiAnalysisPurpose purpose) => _inner.modelFor(purpose);

  @override
  Future<Uint8List> generateImage(String prompt) async {
    await _ensure(ask: true);
    return _inner.generateImage(prompt);
  }
}

/// Store-backed check used by the provider.
Future<bool> hasAiConsent(DataConsentStore store) =>
    store.has(DataConsentScope.ai);
