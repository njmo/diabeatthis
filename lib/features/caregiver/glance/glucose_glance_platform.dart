import 'package:flutter/services.dart';

import 'caregiver_glucose_reading.dart';
import 'glucose_activity_signal_lease.dart';

/// Sensitive data stays inside this device's native presentation cache.
class GlucoseGlancePlatform {
  static const _channel = MethodChannel('pl.diabeatthis.app/glucose_glance');
  const GlucoseGlancePlatform();

  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> configure(String? scope) =>
      _channel.invokeMethod<void>('configure', scope);

  Future<bool> publish(
    String scope,
    CaregiverGlucoseReading reading, {
    AppleActivitySession? activitySignal,
  }) async =>
      await _channel.invokeMethod<bool>(
        activitySignal == null ? 'publish' : 'publishFromActivitySignal',
        {
          'scope': scope,
          ...reading.toPlatformMap(),
          if (activitySignal != null) 'activityId': activitySignal.id,
          if (activitySignal != null)
            'activityExpiresAtMs': activitySignal.expiresAtMs,
        },
      ) ??
      false;

  Future<void> clear(String scope) =>
      _channel.invokeMethod<void>('clear', scope);

  Future<bool> liveActivityAvailable() async =>
      await _channel.invokeMethod<bool>('liveActivityAvailable') ?? false;

  Future<bool> liveActivityActive() async =>
      await _channel.invokeMethod<bool>('liveActivityActive') ?? false;

  Future<AppleActivitySession?> startLiveActivity(String scope) async =>
      AppleActivitySession.fromMap(
        await _channel.invokeMapMethod<Object?, Object?>(
          'startLiveActivity',
          scope,
        ),
      );

  Future<AppleActivitySession?> liveActivitySession(String scope) async =>
      AppleActivitySession.fromMap(
        await _channel.invokeMapMethod<Object?, Object?>(
          'liveActivitySession',
          scope,
        ),
      );

  Future<void> stopLiveActivity() =>
      _channel.invokeMethod<void>('stopLiveActivity');

  Future<bool> setWatchDirectEpoch(String scope, String? epoch) async =>
      await _channel.invokeMethod<bool>('setWatchDirectEpoch', {
        'scope': scope,
        'epoch': epoch,
      }) ??
      false;

  void setWatchProvisionHandler(
    Future<Map<String, Object?>?> Function(
      String epoch,
      String token,
      String nonce,
    )?
    handler, {
    Future<bool> Function(String epoch, String nonce, String phase)?
    acknowledge,
  }) {
    _channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async {
              if (call.arguments is! Map) return null;
              final data = call.arguments as Map;
              final epoch = data['epoch'];
              final nonce = data['nonce'];
              if (epoch is! String || nonce is! String) return null;
              if (call.method == 'ackWatchGlucose') {
                final phase = data['phase'];
                return phase is String
                    ? acknowledge?.call(epoch, nonce, phase)
                    : null;
              }
              final token = data['token'];
              if (call.method != 'provisionWatchGlucose' || token is! String) {
                return null;
              }
              return handler(epoch, token, nonce);
            },
    );
  }

  Future<bool> widgetPushSupported() async =>
      await _channel.invokeMethod<bool>('widgetPushSupported') ?? false;

  Future<String?> widgetPushProject() =>
      _channel.invokeMethod<String>('widgetPushProject');

  Future<String?> widgetPushToken() =>
      _channel.invokeMethod<String>('widgetPushToken');

  Future<int?> widgetCredentialExpiry(String scope) =>
      _channel.invokeMethod<int>('widgetCredentialExpiry', scope);

  Future<bool> installWidgetCredentials({
    required String scope,
    required String sourceURL,
    required String sourceToken,
    required String grant,
    required String expectedToken,
    required int expiresAtMs,
  }) async =>
      await _channel.invokeMethod<bool>('installWidgetCredentials', {
        'scope': scope,
        'sourceURL': sourceURL,
        'sourceToken': sourceToken,
        'grant': grant,
        'expectedToken': expectedToken,
        'expiresAtMs': expiresAtMs,
      }) ??
      false;

  Future<void> clearWidgetCredentials(String scope) =>
      _channel.invokeMethod<void>('clearWidgetCredentials', scope);
}
