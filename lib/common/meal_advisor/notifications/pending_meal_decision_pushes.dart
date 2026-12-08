import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../family_sync/active_child_device_guard.dart';

/// Private notification metadata only. No response contents, doses, meal
/// details or authorization are persisted. Separate keys avoid losing events
/// when the foreground and background isolates write concurrently.
class PendingMealDecisionPushes {
  PendingMealDecisionPushes({
    SharedPreferencesAsync? storage,
    DateTime Function()? clock,
  }) : storage = storage ?? SharedPreferencesAsync(),
       clock = clock ?? DateTime.now;

  final SharedPreferencesAsync storage;
  final DateTime Function() clock;
  static const _prefix = 'deferred_meal_decision_push:';
  static const _originLifetime = Duration(minutes: 5);
  static const _retryLifetime = Duration(minutes: 2);
  static const _limit = 16;

  String _account(String uid) => sha256.convert(utf8.encode(uid)).toString();
  String _scope(String uid, String kind) => '$_prefix${_account(uid)}:$kind:';
  bool _valid(String id) => RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id);
  int get _now => clock().millisecondsSinceEpoch;

  Future<List<({String key, int at})>> _live(
    String uid,
    String kind,
    Duration lifetime,
  ) async {
    final scope = _scope(uid, kind);
    final now = _now;
    final live = <({String key, int at})>[];
    for (final key in await storage.getKeys()) {
      if (!key.startsWith(scope)) continue;
      final at = await storage.getInt(key);
      if (at == null ||
          at > now ||
          now - at >= lifetime.inMilliseconds ||
          !_valid(key.substring(scope.length))) {
        await storage.remove(key);
        continue;
      }
      live.add((key: key, at: at));
    }
    live.sort((a, b) => a.at.compareTo(b.at));
    while (live.length > _limit) {
      await storage.remove(live.removeAt(0).key);
    }
    return live;
  }

  Future<void> _record(
    String uid,
    String id,
    String kind,
    Duration lifetime,
  ) async {
    if (uid.isEmpty || !_valid(id)) return;
    final key = '${_scope(uid, kind)}$id';
    final live = await _live(uid, kind, lifetime);
    if (live.any((record) => record.key == key)) return;
    while (live.length >= _limit) {
      await storage.remove(live.removeAt(0).key);
    }
    await storage.setInt(key, _now);
  }

  /// Called only when the originating installation successfully creates
  /// the request. This marker is not a permit to show a notification.
  Future<void> recordOrigin(String uid, String id) =>
      _record(uid, id, 'origin', _originLifetime);

  /// Point lookup avoids repeatedly scanning all preference keys while
  /// retrying one ID. Expired/future timestamps never authorize recovery.
  Future<bool> _hasLive(
    String uid,
    String id,
    String kind,
    Duration lifetime,
  ) async {
    if (uid.isEmpty || !_valid(id)) return false;
    final key = '${_scope(uid, kind)}$id';
    final at = await storage.getInt(key);
    if (at == null) return false;
    final now = _now;
    if (at > now || now - at >= lifetime.inMilliseconds) {
      await storage.remove(key);
      return false;
    }
    return true;
  }

  Future<bool> hasOrigin(String uid, String id) =>
      _hasLive(uid, id, 'origin', _originLifetime);

  Future<bool> _contains(String uid, String id) async =>
      await _hasLive(uid, id, 'pending', _retryLifetime) &&
      await hasOrigin(uid, id);

  Future<void> defer(String uid, String id) async {
    if (!await hasOrigin(uid, id)) return;
    await _record(uid, id, 'pending', _retryLifetime);
  }

  Future<List<String>> pending(String uid) async {
    final prefix = _scope(uid, 'pending');
    final records = await _live(uid, 'pending', _retryLifetime);
    final originPrefix = _scope(uid, 'origin');
    final origins = (await _live(
      uid,
      'origin',
      _originLifetime,
    )).map((record) => record.key.substring(originPrefix.length)).toSet();
    final ids = <String>[];
    for (final record in records) {
      final id = record.key.substring(prefix.length);
      if (origins.contains(id)) {
        ids.add(id);
      } else {
        await storage.remove(record.key);
      }
    }
    return ids;
  }

  /// Retry one opaque ID. Returns true only when uncertainty remains; the
  /// caller may retry later. A confirmed denial or expiry drops the entry.
  Future<bool> retry({
    required String uid,
    required String id,
    required bool Function() isCurrent,
    required Future<bool> Function() eligible,
    required Future<FamilyDeviceAdmissionState> Function() check,
    required Future<FamilyDeviceAdmissionState> Function() verifyRequest,
    required Future<void> Function() present,
  }) async {
    if (!isCurrent()) return false;
    if (!await eligible() || !await _contains(uid, id)) {
      await remove(uid, id);
      return false;
    }
    if (!isCurrent()) return false;
    final initial = await check();
    if (!isCurrent()) return false;
    if (initial == FamilyDeviceAdmissionState.unavailable) return true;
    if (initial == FamilyDeviceAdmissionState.denied) {
      await remove(uid, id);
      return false;
    }
    final verified = await verifyRequest();
    if (!isCurrent()) return false;
    if (verified == FamilyDeviceAdmissionState.unavailable) return true;
    if (verified == FamilyDeviceAdmissionState.denied) {
      await remove(uid, id);
      return false;
    }
    final admission = await check();
    if (!isCurrent()) return false;
    if (admission == FamilyDeviceAdmissionState.unavailable) return true;
    if (admission == FamilyDeviceAdmissionState.denied) {
      await remove(uid, id);
      return false;
    }
    if (!await eligible() || !await _contains(uid, id)) {
      await remove(uid, id);
      return false;
    }
    if (!isCurrent()) return false;
    // Keep the entry if platform presentation throws; the next attempt
    // repeats all checks. Never expose payload contents in logs or storage.
    await present();
    await remove(uid, id);
    return false;
  }

  Future<void> remove(String uid, String id) =>
      storage.remove('${_scope(uid, 'pending')}$id');

  Future<void> clearPending(String uid) async {
    final scope = _scope(uid, 'pending');
    for (final key in await storage.getKeys()) {
      if (key.startsWith(scope)) await storage.remove(key);
    }
  }

  /// Remove another account's expired/stale notification metadata after an
  /// account switch. Never inspect their request contents.
  Future<void> retainAccount(String uid) async {
    final scope = '$_prefix${_account(uid)}:';
    for (final key in await storage.getKeys()) {
      if (key.startsWith(_prefix) && !key.startsWith(scope)) {
        await storage.remove(key);
      }
    }
  }
}
