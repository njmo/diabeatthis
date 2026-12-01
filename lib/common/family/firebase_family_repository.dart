import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../backend/authenticated_callable_transport.dart';
import '../setup/domain/setup_feature.dart';
import 'family_join_request.dart';
import 'family_pairing_invitation.dart';
import 'family_pairing_member.dart';
import 'family_status.dart';
import 'pairing_code.dart';
import 'secure_family_repository.dart';

/// No offline membership cache: authorization always comes from the server.
class FirebaseFamilyRepository
    with WidgetsBindingObserver
    implements SecureFamilyRepository {
  FirebaseFamilyRepository(
    this.transport, {
    required this.readStatus,
    this.readObservedStatus,
    this.watchDocument,
    this.readInitialMirrorConsent,
  }) {
    status = StreamController<FamilyStatus>.broadcast(
      onListen: refresh,
      onCancel: stop,
    );
    WidgetsBinding.instance.addObserver(this);
  }
  final AuthenticatedCallableTransport transport;
  final Future<Map<String, dynamic>> Function() readStatus;
  late final StreamController<FamilyStatus> status;
  final Future<Map<String, dynamic>> Function(void Function(String))?
  readObservedStatus;
  final Stream<void> Function(String)? watchDocument;
  final Future<Map<String, Object>?> Function(String uid)?
  readInitialMirrorConsent;
  final _documents = <String, StreamSubscription<void>>{};
  Timer? _expiry;
  bool _refreshRequested = false;
  FamilyStatus? _latest;
  bool disposed = false;
  bool loading = false;
  bool active = true;
  int revision = 0;
  @override
  Stream<FamilyStatus> watchStatus() => Stream.multi((listener) {
    final subscription = status.stream.listen(
      listener.add,
      onError: listener.addError,
      onDone: listener.close,
    );
    listener.onCancel = subscription.cancel;
    final latest = _latest;
    if (latest != null) listener.add(latest);
  }, isBroadcast: true);
  @override
  Stream<List<FamilyPairingMember>> watchMembers(SetupDeviceMode mode) =>
      watchStatus().map((value) => value.members);
  @override
  Future<FamilyPairingInvitation> createInvitation(SetupDeviceMode mode) async {
    if (mode != SetupDeviceMode.patient) {
      throw const CallableFailure('permission-denied');
    }
    final data = await transport.call('createFamilyInviteV2', {});
    return FamilyPairingInvitation(
      id: data['id'] as String,
      shortCode: data['shortCode'] as String?,
      expiresAt: data['expiresAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (data['expiresAt'] as num).toInt(),
            ),
      revision: (data['revision'] as num).toInt(),
      code: jsonEncode({
        'v': 1,
        'kind': 'diabeatthis-family',
        'inviteId': data['id'],
        'token': data['token'],
      }),
    );
  }

  @override
  Future<void> requestJoin(String qrCode) async {
    if (qrCode.length > 1024) throw const CallableFailure('invalid-argument');
    final value = jsonDecode(qrCode) as Map<String, dynamic>;
    if (value.length != 4 ||
        value['v'] != 1 ||
        value['kind'] != 'diabeatthis-family' ||
        value['inviteId'] is! String ||
        value['token'] is! String) {
      throw const CallableFailure('invalid-argument');
    }
    await transport.call('requestFamilyJoinV2', {
      'inviteId': value['inviteId'],
      'token': value['token'],
    });
    await refresh();
  }

  @override
  Future<void> requestJoinByCode(String code) async {
    if (!isValidPairingCode(code)) {
      throw const CallableFailure('invalid-argument');
    }
    await transport.call('requestFamilyJoinV2', {
      'code': code.trim().toUpperCase(),
    });
    await refresh();
  }

  @override
  Future<void> decide(String invitationId, {required bool approve}) async {
    final uid = transport.currentUid();
    final consent = approve && uid != null
        ? await readInitialMirrorConsent?.call(uid)
        : null;
    await transport.call('decideFamilyJoinV2', {
      'inviteId': invitationId,
      'approve': approve,
      if (consent != null) 'mirrorConsent': consent,
    }, expectedUid: uid);
    await refresh();
  }

  @override
  Future<void> disconnect(String memberId) async {
    final uid = transport.currentUid();
    try {
      await transport.call('disconnectFamilyMemberV2', {
        'memberId': memberId,
      }, expectedUid: uid);
    } on CallableFailure catch (failure) {
      if (failure.code != 'unavailable' ||
          failure.rejectionCode != null ||
          uid == null ||
          memberId != 'self') {
        rethrow;
      }
      // The operation can commit before the client receives the response.
      final current = await readStatus();
      if (transport.currentUid() != uid || current['familyId'] != null) rethrow;
    }
    await refresh();
  }

  @override
  Future<void> finalizeSetup() => readStatus().then((_) {});
  @override
  Future<void> refresh() async {
    if (disposed || !active || !status.hasListener) return;
    if (loading) {
      _refreshRequested = true;
      return;
    }
    _expiry?.cancel();
    _refreshRequested = false;
    loading = true;
    final watched = <String>{};
    final session = revision;
    try {
      final readObserved = readObservedStatus;
      final data = readObserved == null
          ? await readStatus()
          : await readObserved((path) {
              if (session != revision) return;
              watched.add(path);
              final watch = watchDocument;
              if (watch == null) return;
              _documents.putIfAbsent(
                path,
                () => watch(path).listen(
                  (_) => unawaited(refresh()),
                  onError: (Object error) => unawaited(refresh()),
                ),
              );
            });
      if (disposed || !active || session != revision) return;
      for (final path in _documents.keys.toList()) {
        if (!watched.contains(path)) {
          unawaited(_documents.remove(path)!.cancel());
        }
      }
      final expiresAt = data['expiresAt'] as int?;
      if (expiresAt != null) {
        _expiry = Timer(
          DateTime.fromMillisecondsSinceEpoch(
            expiresAt,
          ).difference(DateTime.now()),
          refresh,
        );
      }
      final pending = data['pending'] as Map?;
      final next = FamilyStatus(
        members: (data['members'] as List).map((raw) {
          final member = Map<String, dynamic>.from(raw as Map);
          return FamilyPairingMember(
            id: member['id'] as String,
            displayName: member['displayName'] as String,
            role: FamilyMemberRole.values.byName(member['role'] as String),
            invitationId: member['invitationId'] as String,
            photoUrl: member['photoUrl'] as String?,
            canDisconnect: member['canDisconnect'] == true,
          );
        }).toList(),
        pending: pending == null
            ? null
            : FamilyJoinRequest(
                email: pending['email'] as String? ?? '',
                id: pending['id'] as String,
                displayName: pending['displayName'] as String,
                photoUrl: pending['photoUrl'] as String?,
              ),
        canLeave: data['canLeave'] == true,
        joinState: data['joinState'] as String?,
        invitationState: data['invitationState'] as String?,
        activeInvitationId: data['activeInvitationId'] as String?,
        activeInvitationRevision:
            (data['activeInvitationRevision'] as num?)?.toInt() ?? 0,
      );
      _latest = next;
      status.add(next);
    } catch (_) {
      if (!disposed && active && session == revision) {
        _latest = null;
        status.addError(const CallableFailure('unavailable'));
      }
    } finally {
      loading = false;
      if (_refreshRequested) unawaited(refresh());
    }
  }

  void stop() {
    revision++;
    _latest = null;
    _expiry?.cancel();
    _refreshRequested = false;
    for (final subscription in _documents.values) {
      unawaited(subscription.cancel());
    }
    _documents.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) {
      unawaited(refresh());
    } else {
      stop();
    }
  }

  void dispose() {
    disposed = true;
    stop();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(status.close());
  }
}
