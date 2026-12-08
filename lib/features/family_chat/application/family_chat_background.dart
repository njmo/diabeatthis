import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../common/backend/authenticated_callable_transport.dart';
import '../../../core/logger/logger.dart';
import '../../../core/notifications/domain/models/hash_notification_id_factory.dart';
import '../../../core/notifications/domain/models/notification_event_type.dart';
import '../../../core/notifications/domain/models/notification_key.dart';
import '../../family_request/data/firestore_family_request_database.dart';
import '../../family_request/domain/family_request.dart';
import '../../family_request/domain/family_request_database.dart';
import '../data/family_chat_database.dart';
import '../data/family_chat_notification_platform.dart';
import '../data/firestore_family_chat_reads.dart';
import '../data/firestore_family_chat_receipts.dart';
import '../data/firestore_family_chat_writer.dart';
import '../domain/family_chat_conversation_id.dart';
import '../domain/family_chat_push_reference.dart';
import '../domain/family_treatment_authorization.dart';

FamilyChatNotice familyChatNotice(String scope, String messageId) {
  final tag = '${familyChatNotificationTagPrefix(scope)}$messageId';
  final bytes = sha256.convert(utf8.encode(tag)).bytes;
  final entityId = bytes[0] << 24 | bytes[1] << 16 | bytes[2] << 8 | bytes[3];
  return (
    id: const HashNotificationIdFactory().create(
      NotificationKey(
        type: NotificationEventType.familyChat,
        entityId: entityId,
      ),
    ),
    tag: tag,
  );
}

class FamilyChatPushView {
  const FamilyChatPushView(
    this.guard,
    this.config,
    this.message,
    this.target, {
    this.elapsedMilliseconds,
  });
  final Map<String, dynamic> guard, config, message;
  final String target;
  final int Function()? elapsedMilliseconds;
  FamilyChatNotice get notice =>
      familyChatNotice(guard['scope'] as String, message['id'] as String);
  int? get remainingLifetime {
    var until = message['expiresAt'] as int?;
    if (message['kind'] == 'lowTreatment') {
      final clinical = message['treatment']?['validUntil'] as int? ?? 0;
      if (until == null || clinical < until) until = clinical;
    }
    final requestEnd = message['requestExpiresAt'] as int?;
    if (requestEnd != null && (until == null || requestEnd < until)) {
      until = requestEnd;
    }
    return until == null
        ? null
        : (until -
                  (config['serverTime'] as int) -
                  (elapsedMilliseconds?.call() ?? 0))
              .clamp(0, 2147483647);
  }

  FamilyChatPushView withInboxRevision(String revision) => FamilyChatPushView(
    {...guard, 'inboxRevision': revision},
    config,
    message,
    target,
    elapsedMilliseconds: elapsedMilliseconds,
  );

  Map<String, dynamic> get payload => {
    'type': 'familyChat',
    ...guard,
    'messageId': message['id'],
    if (message['conversationId'] case final String conversationId)
      'conversationId': conversationId,
    'historyGeneration': message['historyGeneration'] ?? 0,
    'target': target,
    if (message['kind'] == 'lowTreatment' &&
        familyTreatmentAuthorizationFromConfig(config) != null) ...{
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'authorization': familyTreatmentAuthorizationJson(
        familyTreatmentAuthorizationFromConfig(config)!,
      ),
    },
  };
}

abstract interface class FamilyChatPushPresenter {
  Future<void> show(FamilyChatPushView view);
  Future<void> cancel(FamilyChatNotice notice);
  Future<void> replyCompleted(FamilyChatNotice notice, FamilyChatPushView view);
  Future<void> pending(FamilyChatPushView view, {required bool needsTicket});
}

/// Background work never activates a guard; only fresh foreground identity can.
class FamilyChatBackground {
  const FamilyChatBackground({
    required this.db,
    required this.currentUid,
    required this.presenter,
    this.rolloutEnabled = true,
    this.clock = DateTime.now,
    this.shouldPresent,
    this.firestoreReceipts,
    this.firestoreReads,
    this.firestoreWriter,
    this.requestDatabase,
    this.deviceAdmission,
  });
  static final _unreadChanges = StreamController<String>.broadcast();

  /// Notifies sessions after an incoming message or local read receipt commits.
  static Stream<String> get unreadChanges => _unreadChanges.stream;

  final bool rolloutEnabled;
  final DateTime Function() clock;
  final bool Function(String target)? shouldPresent;
  final FamilyChatDatabase db;
  final FirestoreFamilyChatReceipts? firestoreReceipts;
  final FirestoreFamilyChatReads? firestoreReads;
  final FirestoreFamilyChatWriter? firestoreWriter;
  final FamilyRequestDatabase? requestDatabase;
  final String? Function() currentUid;
  final Future<bool> Function(String uid)? deviceAdmission;
  final FamilyChatPushPresenter presenter;
  bool _id(Object? value) =>
      value is String && RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value);

  Future<void> acknowledge({
    required String uid,
    required String scope,
    required String messageId,
    required bool read,
    required Future<bool> Function() allowRequest,
    String? conversationId,
  }) async {
    final items = <Map<String, Object?>>[
      {
        'messageId': messageId,
        'read': read,
        if (conversationId != null) 'conversationId': conversationId,
      },
    ];
    final receipts = firestoreReceipts;
    if (receipts == null) throw const CallableFailure('unavailable');
    final [_, String familyId, String epoch] = jsonDecode(scope) as List;
    await receipts.acknowledge(
      uid: uid,
      familyId: familyId,
      epoch: epoch,
      items: items,
      allowRequest: allowRequest,
    );
  }

  Future<FamilyChatPushView?> _validated(
    Map<String, dynamic> data, {
    Map<String, dynamic>? requiredGuard,
  }) async {
    final conversationId = data['conversationId'];
    if (conversationId is! String ||
        !isFamilyChatPushReference(data, requireMessageId: true)) {
      return null;
    }
    final uid = data['uid'] as String;
    if (currentUid() != uid ||
        (deviceAdmission != null && !await deviceAdmission!(uid)))
      return null;
    final guard = await db.activeChat();
    final scope = jsonEncode([uid, data['familyId'], data['epoch']]);
    if (guard['enabled'] != true ||
        guard['uid'] != uid ||
        guard['scope'] != scope ||
        requiredGuard != null &&
            [
              'uid',
              'scope',
              'stamp',
            ].any((key) => guard[key] != requiredGuard[key])) {
      return null;
    }
    final watch = Stopwatch()..start();
    final sdk = firestoreReceipts;
    if (sdk == null) return null;
    final reads =
        firestoreReads ?? FirestoreFamilyChatReads(sdk.firestore, currentUid);
    final config = await reads.fetchConfiguration(uid);
    if (currentUid() != uid ||
        config['uid'] != uid ||
        config['familyId'] != data['familyId'] ||
        config['epoch'] != data['epoch'] ||
        config['account']?['enabled'] != true ||
        config['policy']?['enabled'] != true ||
        config['members'] is! List ||
        config['serverTime'] is! int) {
      return null;
    }
    final observed = config['historyGeneration'] ?? 0;
    if (observed is! int || observed < 0) return null;
    final admitted = await db.withChatGuard(guard, () async {
      if (currentUid() != uid) return false;
      final history = await db.observeHistoryGeneration(scope, observed);
      return observed >= (history['confirmed'] as int? ?? 0);
    });
    if (admitted != true) return null;
    for (final notice in await db.historyCancellationIntents(scope)) {
      try {
        await presenter.cancel(notice);
        await db.confirmCancelled(notice);
      } catch (_) {
        // Keep the durable cancellation intent for the next synchronization.
      }
    }
    if (currentUid() != uid) return null;
    final received = await reads.fetchMessageStates(
      uid: uid,
      familyId: data['familyId'] as String,
      ids: [data['messageId'] as String],
      policy: config['policy'] as Map,
      conversationId: conversationId,
      config: config,
      allowRequest: () => _allowRequest(
        uid: uid,
        scope: scope,
        stamp: guard['stamp'] as String,
        historyGeneration: observed,
      ),
    );
    final rows = received['messages'] as List;
    if (rows.length != 1) return null;
    final message = Map<String, dynamic>.from(rows.single as Map);
    final generation = message['historyGeneration'] ?? 0;
    if (generation is! int ||
        generation != observed ||
        !await db.historyAllows(scope, generation) ||
        requiredGuard != null &&
            requiredGuard['historyGeneration'] != generation) {
      return null;
    }
    if (message['id'] != data['messageId'] ||
        message['conversationId'] != conversationId ||
        message['senderUid'] == uid ||
        message['participants']?[uid] != data['epoch'] ||
        message['receipts']?[uid] == null) {
      return null;
    }
    final resultTime = received['serverTime'];
    final configTime = config['serverTime'] as int;
    final time = resultTime is int && resultTime > configTime
        ? resultTime
        : configTime;
    if (message['expiresAt'] != null && (message['expiresAt'] as int) <= time) {
      return null;
    }
    if (message['kind'] == 'lowTreatment') {
      return null;
    }
    if (message['kind'] == 'familyRequest') {
      final requestId = message['requestId'];
      if (requestId is! String || !_id(requestId)) return null;
      final requests =
          requestDatabase ?? FirestoreFamilyRequestDatabase(sdk.firestore);
      final request = await requests.read((
        familyId: data['familyId'] as String,
        requestId: requestId,
      ));
      if (currentUid() != uid ||
          request == null ||
          request.recipient.uid != uid ||
          request.recipient.epoch != data['epoch'] ||
          request.status != FamilyRequestStatus.pending ||
          request.sender.uid != message['senderUid']) {
        return null;
      }
      final details = request.details;
      if (details is! TreatmentRequestDetails) return null;
      message['requestExpiresAt'] = request.expiresAt.millisecondsSinceEpoch;
      message['requestTreatment'] = {
        'foodName': details.foodName,
        'quantity': details.quantity,
        'unit': details.unit,
        'carbs': details.carbohydrates,
      };
    }
    final peers = (message['participants'] as Map).keys
        .where((key) => key != uid)
        .toList();
    if (message['conversationId'] != 'family' && peers.length != 1) return null;
    final target = message['conversationId'] == 'family'
        ? 'family'
        : peers.single as String;
    final view = FamilyChatPushView(
      {...guard, 'historyGeneration': generation},
      {...config, 'serverTime': time},
      message,
      target,
      elapsedMilliseconds: () => watch.elapsedMilliseconds,
    );
    return view.remainingLifetime == 0 ? null : view;
  }

  Future<bool> receive(Map<String, dynamic> data) async {
    if (!rolloutEnabled) return false;
    final view = await _validated(data);
    if (view == null) return false;
    final guard = view.guard, message = view.message;
    final scope = guard['scope'] as String,
        uid = guard['uid'] as String,
        id = message['id'] as String;
    final saved = await db.withChatGuard(guard, () async {
      if (currentUid() != uid) return false;
      final saved = await db.saveMessage(
        scope,
        view.target,
        message,
        serverNow:
            (view.config['serverTime'] as int) +
            (view.elapsedMilliseconds?.call() ?? 0),
      );
      if (!saved) return false;
      await db.queueReceipt(scope, id, false);
      return true;
    });
    if (saved == true) _unreadChanges.add(scope);
    if (currentUid() == uid) {
      await FamilyChatNotificationPlatform.cancel(
        db,
        await db.historyCancellationIntents(scope),
        operation: presenter.cancel,
        keepTrying: () => false,
      );
    }
    if (saved != true) return false;
    await presentIncoming(view);
    if (currentUid() == uid &&
        await db.historyAllows(scope, guard['historyGeneration'] as int)) {
      final capturedUid = uid;
      final capturedScope = scope;
      final capturedStamp = guard['stamp'] as String;
      final capturedHistoryGen = guard['historyGeneration'] as int;
      await acknowledge(
        uid: capturedUid,
        scope: capturedScope,
        messageId: id,
        conversationId: message['conversationId'] as String,
        read: false,
        allowRequest: () => _allowRequest(
          uid: capturedUid,
          scope: capturedScope,
          stamp: capturedStamp,
          historyGeneration: capturedHistoryGen,
        ),
      );
      await db.withChatGuard(guard, () => db.completeReceipt(scope, id, false));
    }
    return true;
  }

  /// Uses the same journal for push and authenticated foreground sync.
  Future<void> presentIncoming(FamilyChatPushView view) async {
    final guard = view.guard;
    final scope = guard['scope'] as String;
    final uid = guard['uid'] as String;
    final id = view.message['id'] as String;
    if (currentUid() != uid ||
        (deviceAdmission != null && !await deviceAdmission!(uid)) ||
        view.message['senderUid'] == uid ||
        view.message['participants']?[uid] != view.config['epoch'] ||
        view.message['receipts']?[uid] == null ||
        view.message['kind'] == 'lowTreatment' &&
            view.message['treatmentResult'] != null ||
        view.remainingLifetime == 0) {
      return;
    }
    final cached = await db.message(scope, id);
    final locallyRead = await db.locallyRead(scope, id);
    if (cached != null &&
        cached['expiresAt'] == view.message['expiresAt'] &&
        cached['_notificationSuppressed'] != true &&
        cached['receipts']?[uid]?['readAt'] == null &&
        (cached['kind'] != 'question' ||
            !await db.hasAuthoredReply(scope, uid, id)) &&
        !locallyRead) {
      if (shouldPresent?.call(view.target) == false) {
        Log.d('FamilyChatPush', 'Notification suppressed by UI visibility');
        return;
      }
      final presented = await db.presentNotification(
        guard,
        view.notice,
        show: () async {
          final latest = await db.message(scope, id);
          if (currentUid() != uid ||
              !(shouldPresent?.call(view.target) ?? true) ||
              latest == null ||
              latest['_notificationSuppressed'] == true ||
              latest['receipts']?[uid]?['readAt'] != null ||
              latest['expiresAt'] != view.message['expiresAt'] ||
              (latest['kind'] == 'question' &&
                  await db.hasAuthoredReply(scope, uid, id)) ||
              await db.locallyRead(scope, id)) {
            return;
          }
          await presenter.show(
            view.withInboxRevision(
              await db.notificationInboxRevision(uid, scope),
            ),
          );
          Log.d('FamilyChatPush', 'Notification handed to presenter');
        },
        cancel: () => presenter.cancel(view.notice),
      );
      if (!presented) {
        Log.d('FamilyChatPush', 'Notification journal skipped presentation');
      }
    }
  }

  /// The reply is queued locally before transmission and keeps its ID on retry.
  Future<bool> reply(
    Map<String, dynamic> payload,
    String input, {
    int? answerIndex,
  }) async {
    if (!rolloutEnabled) return false;
    if (payload['type'] != 'familyChat') return false;
    final required = {
      'uid': payload['uid'],
      'scope': payload['scope'],
      'stamp': payload['stamp'],
      'historyGeneration': payload['historyGeneration'] ?? 0,
    };
    final cached = await _cachedReply(payload, required);
    if (cached == null) return false;
    if (answerIndex != null) {
      final answers = cached.message['answers'];
      if (cached.message['kind'] != 'question' ||
          answers is! List ||
          answerIndex < 0 ||
          answerIndex >= answers.length ||
          answers[answerIndex] is! String) {
        return false;
      }
      input = answers[answerIndex] as String;
    }
    final text = input.trim();
    if (text.isEmpty || text.length > 64000) return false;
    final guard = cached.guard,
        uid = guard['uid'] as String,
        scope = guard['scope'] as String;
    final parent = payload['messageId'] as String;
    final digest = sha256.convert(utf8.encode(text)).toString();
    final key = 'notificationReply:$scope:$parent';
    final sdk = firestoreReceipts;
    if (sdk != null) {
      final config = cached.config['members'] is List
          ? cached.config
          : await FirestoreFamilyChatReads(
              sdk.firestore,
              currentUid,
            ).fetchConfiguration(uid);
      final stamp = guard['stamp'] as String;
      final generation = guard['historyGeneration'] as int;
      Future<bool> allowed() => _allowRequest(
        uid: uid,
        scope: scope,
        stamp: stamp,
        historyGeneration: generation,
      );
      if (jsonEncode([uid, config['familyId'], config['epoch']]) != scope ||
          !await allowed()) {
        return false;
      }
      final writer =
          firestoreWriter ?? FirestoreFamilyChatWriter(sdk.firestore);
      final family = config['familyId'] as String;
      final childUid = FirestoreFamilyChatWriter.childUid(config);
      final conversation = familyChatConversationId(
        uid,
        cached.target,
        childUid,
      );
      final id = writer.allocateId(family);
      final acquired = await db.withChatGuard(guard, () async {
        if (currentUid() != uid ||
            await db.metadata(key) != null ||
            await db.hasAuthoredReply(scope, uid, parent)) {
          return false;
        }
        await db.setMetadata(key, {
          'id': id,
          'digest': digest,
          'expiresAt': cached.message['expiresAt'],
        });
        return true;
      });
      if (acquired != true || !await allowed()) return false;
      final sending = writer.send(
        uid: uid,
        familyId: family,
        messageId: id,
        targetUid: cached.target,
        childUid: childUid,
        senderDisplayName: FirestoreFamilyChatWriter.displayName(uid, config),
        eligibleParticipants: FirestoreFamilyChatWriter.eligibleParticipants(
          config,
        ),
        accountOffGeneration: config['account']['offGeneration'] as int? ?? 0,
        familyOffGeneration: config['policy']['offGeneration'] as int? ?? 0,
        text: text,
        kind: 'answer',
        answers: const [],
        replyTo: parent,
        answerIndex: answerIndex,
      );
      var confirmed = true;
      try {
        await sending.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // The native SDK owns the queued write after the Android callback ends.
        confirmed = false;
      }
      if (!await allowed()) return true;
      final markedRead = await db.withChatGuard(guard, () async {
        if (currentUid() != uid) return false;
        await db.queueReceipt(scope, parent, true);
        if (confirmed) {
          await db.markMessageNotificationForCancellation(scope, parent);
        }
        return true;
      });
      if (markedRead == true && await allowed()) {
        _unreadChanges.add(scope);
        if (!confirmed) return true;
        try {
          await presenter.cancel(cached.notice);
          await db.confirmCancelled(cached.notice);
        } catch (error) {
          Log.w(
            'FamilyChatPush',
            'Could not cancel replied notice (${error.runtimeType})',
          );
        }
        try {
          if (!await allowed()) return true;
          await acknowledge(
            uid: uid,
            scope: scope,
            messageId: parent,
            conversationId: conversation,
            read: true,
            allowRequest: allowed,
          );
          await db.withChatGuard(
            guard,
            () => db.completeReceipt(scope, parent, true),
          );
        } catch (error) {
          Log.w(
            'FamilyChatPush',
            'Reply read receipt remains queued (${error.runtimeType})',
          );
        }
      }
      return true;
    }
    return false;
  }

  /// Final admission check the transport runs after identity resolution.
  ///
  /// Each async read is followed by a synchronous account recheck, so an OFF,
  /// account switch or durable history clear (possibly from another SQLite
  /// connection) that lands while identity or a fence read is pending blocks
  /// the request before anything is posted.
  Future<bool> _allowRequest({
    required String uid,
    required String scope,
    required String stamp,
    required int? historyGeneration,
  }) async {
    if (currentUid() != uid) return false;
    if (deviceAdmission != null && !await deviceAdmission!(uid)) return false;
    if (currentUid() != uid) return false;
    if (await db.fence.accountRevocation(uid) != null) return false;
    if (currentUid() != uid) return false;
    // Captured guard (and durable history when captured) is verified under
    // the writer lock and re-read after the synchronous action, so a same-UID
    // OFF->ON by another actor cannot slip through.
    final admitted = await db.withChatGuard({
      'uid': uid,
      'scope': scope,
      'stamp': stamp,
      'historyGeneration': ?historyGeneration,
    }, () async => currentUid() == uid);
    return admitted == true && currentUid() == uid;
  }

  Future<FamilyChatPushView?> _cachedReply(
    Map<String, dynamic> payload,
    Map<String, dynamic> required,
  ) async {
    final uid = payload['uid'] as String, scope = payload['scope'] as String;
    if (currentUid() != uid ||
        (deviceAdmission != null && !await deviceAdmission!(uid)) ||
        !_id(payload['messageId']) ||
        !_id(payload['target'])) {
      return null;
    }
    final generation = required['historyGeneration'];
    if (generation is! int || !await db.historyAllows(scope, generation)) {
      return null;
    }
    final guard = await db.activeChat();
    if (guard['enabled'] != true ||
        ['uid', 'scope', 'stamp'].any((key) => guard[key] != required[key])) {
      return null;
    }
    final parts = jsonDecode(scope) as List;
    if (parts.length != 3 || parts.first != uid) return null;
    final saved = await db.metadata('account:$uid');
    if (saved != null &&
        (saved['account']?['enabled'] != true ||
            saved['policy']?['enabled'] != true ||
            jsonEncode([uid, saved['familyId'], saved['epoch']]) != scope)) {
      return null;
    }
    final wall = clock().millisecondsSinceEpoch;
    final trusted =
        saved?['_observedLocalAt'] is int &&
        wall >= (saved!['_observedLocalAt'] as int);
    final now = trusted
        ? [
            wall + (saved['_serverOffset'] as int? ?? 0),
            saved['_lastServerNow'] as int? ?? 0,
          ].reduce((a, b) => a > b ? a : b)
        : wall;
    var target = payload['target'] as String;
    final cached = await db.message(scope, payload['messageId'] as String);
    final message =
        cached ??
        <String, dynamic>{
          'id': payload['messageId'],
          'senderUid': target,
          if (target == 'family') 'conversationId': 'family',
          'text': '',
          'answers': <String>[],
          'sentAt': now,
          'expiresAt': null,
        };
    if (cached != null &&
        ((cached['historyGeneration'] ?? 0) != generation ||
            cached['participants']?[uid] != parts[2] ||
            cached['receipts']?[uid] == null)) {
      return null;
    }
    if (cached != null) {
      final peers = (cached['participants'] as Map).keys
          .where((key) => key != uid)
          .toList();
      if (cached['conversationId'] != 'family' && peers.length != 1) {
        return null;
      }
      target = cached['conversationId'] == 'family'
          ? 'family'
          : peers.single as String;
    }
    return FamilyChatPushView(
      {...guard, 'historyGeneration': generation},
      {
        ...?saved,
        'uid': uid,
        'familyId': parts[1],
        'epoch': parts[2],
        'serverTime': now,
        '_clockTrusted':
            trusted &&
            cached != null &&
            (cached['expiresAt'] == null || (cached['expiresAt'] as int) > now),
      },
      message,
      target,
    );
  }
}
