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

/// Blocks AI requests until the user has consented to that purpose. Meal,
/// day and photo analysis need AI consent; icon lookups and icon images need
/// icon consent. Feature requests may ask interactively through
/// [requestConsent]; automatic icon lookups never ask and are skipped.
/// Only the connection test, which sends no user data, is not gated.
class ConsentGatedAiService implements AiService {
  ConsentGatedAiService({
    required AiService inner,
    required Future<bool> Function(DataConsentScope scope) hasConsent,
    Future<bool> Function(DataConsentScope scope)? requestConsent,
  }) : _inner = inner,
       _hasConsent = hasConsent,
       _requestConsent = requestConsent;

  final AiService _inner;
  final Future<bool> Function(DataConsentScope scope) _hasConsent;
  final Future<bool> Function(DataConsentScope scope)? _requestConsent;

  static DataConsentScope? scopeFor(AiAnalysisPurpose purpose) =>
      switch (purpose) {
        AiAnalysisPurpose.analysis ||
        AiAnalysisPurpose.photo => DataConsentScope.ai,
        AiAnalysisPurpose.iconSuggestion => DataConsentScope.icons,
        AiAnalysisPurpose.connectionTest => null,
      };

  static bool mayAsk(AiAnalysisPurpose purpose) => switch (purpose) {
    AiAnalysisPurpose.analysis || AiAnalysisPurpose.photo => true,
    AiAnalysisPurpose.iconSuggestion ||
    AiAnalysisPurpose.connectionTest => false,
  };

  Future<void> _ensure(DataConsentScope scope, {required bool ask}) async {
    if (await _hasConsent(scope)) return;
    if (ask && (await _requestConsent?.call(scope) ?? false)) return;
    throw const AiConsentRequiredException();
  }

  @override
  Future<LocalLlmResponse> analyze(
    LocalLlmRequest request, {
    AiAnalysisPurpose purpose = AiAnalysisPurpose.analysis,
  }) async {
    final scope = scopeFor(purpose);
    if (scope != null) await _ensure(scope, ask: mayAsk(purpose));
    return _inner.analyze(request, purpose: purpose);
  }

  @override
  String modelFor(AiAnalysisPurpose purpose) => _inner.modelFor(purpose);

  @override
  Future<Uint8List> generateImage(String prompt) async {
    await _ensure(DataConsentScope.icons, ask: true);
    return _inner.generateImage(prompt);
  }
}
