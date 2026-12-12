import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show QueryRow;
import 'package:flutter/foundation.dart';

import '../../../../common/backend/authenticated_callable_transport.dart';
import '../../../../common/identifiers/create_uuid.dart';
import '../../../../core/logger/logger.dart';
import '../../../family_request/data/firestore_family_request_database.dart';
import '../../../family_request/domain/family_request.dart';
import '../../data/family_chat_database.dart';
import '../../data/family_chat_guard_fence.dart';
import '../../data/family_chat_notification_platform.dart';
import '../../data/firestore_family_chat_history.dart';
import '../../data/firestore_family_chat_reads.dart';
import '../../data/firestore_family_chat_receipts.dart';
import '../../data/firestore_family_chat_writer.dart';
import '../../domain/family_chat_retention_cycle.dart';
import '../../domain/family_question_reply_state.dart';
import '../family_chat_background.dart';

/// One authenticated account and membership generation per live session.
class FamilyChatSession extends ChangeNotifier {
  FamilyChatSession({
    required this.uid,
    required this.db,
    required this.isCurrentAccount,
    this.chatReader,
    this.deviceAdmission,
    this.localDeviceAdmission,
    this.inboxUpdates,
    this.expectedScope,
    this.notificationPresenter,
    this.isChatVisible,
    this.loadHistoryWhenHidden = true,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;
  final String uid;
  final FirestoreFamilyChatReads? chatReader;
  final Future<bool> Function(String uid)? deviceAdmission;
  final Future<bool> Function(String uid)? localDeviceAdmission;
  final Stream<String?> Function({
    required String uid,
    required String familyId,
    required String epoch,
  })?
  inboxUpdates;
  final FamilyChatDatabase db;
  final bool Function() isCurrentAccount;
  final String? expectedScope;
  final FamilyChatPushPresenter? notificationPresenter;
  final bool Function()? isChatVisible;
  final bool loadHistoryWhenHidden;
  final DateTime Function() clock;
  Map<String, dynamic>? config;
  String? scope;
  String? error;
  bool busy = false;
  bool _disposed = false;
  bool _invalidated = false;
  bool get isInvalidated => _invalidated;
  Future<void>? _invalidation;
  bool _suspended = false;
  bool _serverVerified = false;
  String? _cachedDraftVersion;
  String? _cachedComposerScope;
  bool _appForeground = false;
  bool _chatVisible = false;
  String? _focusedConversation;
  bool _hasQueuedSends = false;
  bool _outboundPending = false;
  int _queuedRetryAttempts = 0;
  Timer? _queuedRetry;
  static const _queuedRetryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 16),
    Duration(seconds: 30),
  ];

  /// A transient ACK failure left durable receipts for the bounded retry.
  bool _receiptsPending = false;
  static const _statesBatch = 50;
  static const _statesNecessaryCap = 40;
  int _statesNecessaryOffset = 0;
  int _statesTargetOffset = 0;
  final _statesCursor = <String, int>{};
  bool _syncQueued = false;
  bool _syncAgain = false;
  final _receiptFlushQueued = <(String, String, int)>{};
  final _receiptFlushAgain = <(String, String, int)>{};
  final _shortcutSyncQueued = <(String, String)>{};
  final _shortcutSyncAgain = <(String, String)>{};
  Future<void> _operations = Future.value();
  Future<void> _draftOperations = Future.value();
  final _elapsed = Stopwatch()..start();
  int? _serverAnchor;
  int _timeHighWatermark = 0;
  int _generation = 0;
  int _serverOffset = 0;
  StreamSubscription<String?>? _inboxSubscription;
  StreamSubscription<String>? _rosterSubscription;
  String? _watchedRosterScope;
  String? _watchedInboxScope;
  StreamSubscription<List<Map<String, dynamic>>>? _directSubscription;
  String? _directWatchKey;
  int _directWatchGeneration = 0;
  bool _directReceiveQueued = false;
  final _directReceiveRows = <String, Map<String, dynamic>>{};
  Timer? _directRetry;
  int _directRetryAttempts = 0;
  final _directPending = <String, Map<String, dynamic>>{};
  final _migratingSends = <(String, String)>{};
  Timer? _retentionBoundary;
  final _history = <String, List<Map<String, dynamic>>>{};
  final _historySyncedTargets = <String>{};
  final _before = <String, int>{};
  final _beforeId = <String, String>{};
  final _olderCursor = <String, int>{};
  final _olderCursorId = <String, String>{};
  final _latestFirst = <String, (int, String?)>{};
  final _pageRevisions = <String, int>{};
  Map<String, dynamic> _unread = {'count': 0};
  StreamSubscription<String>? _notificationUnreadChanges;
  int get unreadCount => enabled ? _unread['count'] as int : 0;
  bool get hasUnread =>
      enabled &&
      !historyClearPending &&
      (unreadCount > 0 || threads.any((thread) => thread['hasUnread'] == true));
  String? get unreadSender => enabled ? _unread['senderUid'] as String? : null;

  /// Null means the server has no authoritative summary for this conversation.
  bool? hasUnreadIn(String target) {
    if (!enabled || historyClearPending) return null;
    final row = threads.where((row) => row['targetUid'] == target).firstOrNull;
    return row?['hasUnread'] as bool?;
  }

  Future<Map<String, dynamic>> _withChatAccess(
    Future<Map<String, dynamic>> Function(
      FirestoreFamilyChatReads,
      Map<String, dynamic>,
      Future<bool> Function(),
    )
    operation,
  ) async {
    final reader = chatReader;
    final currentConfig = config;
    if (reader == null || currentConfig == null) {
      throw const CallableFailure('unavailable');
    }
    final capturedUid = uid;
    final capturedScope = scope;
    final capturedStamp = _guardStamp;
    final capturedGeneration = _generation;
    final capturedHistory = _historyMinimum;
    bool unchanged() =>
        active &&
        enabled &&
        capturedScope != null &&
        scope == capturedScope &&
        _guardStamp == capturedStamp &&
        _generation == capturedGeneration;
    Future<bool> allowRequest() async {
      if (!unchanged()) return false;
      if (!await _remoteAdmission()) return false;
      if (!unchanged()) return false;
      if (await db.fence.accountRevocation(capturedUid) != null) {
        return false;
      }
      if (!unchanged()) return false;
      // Fence (enabled/uid/scope/stamp), OFF latch and durable history are
      // verified under the writer lock and re-read after the action, so a
      // same-UID OFF->ON or history clear by another connection/isolate
      // during these reads cannot slip through. Only a synchronous check
      // runs inside the writer.
      final admitted = await db.withChatGuard({
        'uid': capturedUid,
        'scope': capturedScope,
        'stamp': capturedStamp,
        'historyGeneration': capturedHistory,
      }, () async => unchanged());
      // Final synchronous recheck after every await.
      return admitted == true && unchanged();
    }

    return operation(reader, currentConfig, allowRequest);
  }

  Future<Map<String, dynamic>> _writeShortcuts(
    List values,
    int expectedRevision, {
    required bool orderOnly,
  }) => _withChatAccess(
    (reader, config, allowRequest) => reader.writeShortcuts(
      uid: uid,
      familyId: config['familyId'] as String,
      epoch: config['epoch'] as String,
      canShareQuestions: isCaregiver,
      orderOnly: orderOnly,
      expectedRevision: expectedRevision,
      values: values,
      allowRequest: allowRequest,
    ),
  );

  Future<Map<String, dynamic>> _clearHistory(Map<String, Object?> intent) =>
      _withChatAccess(
        (reader, config, allowRequest) =>
            FirestoreFamilyChatHistory(
              reader.firestore,
              reader.currentUid,
            ).clear(
              uid: uid,
              intent: intent,
              serverNow: serverNow,
              allowRequest: allowRequest,
            ),
      );

  Future<Map<String, dynamic>> _acknowledge(List<Map<String, Object?>> items) =>
      _withChatAccess(
        (reader, config, allowRequest) =>
            FirestoreFamilyChatReceipts(
              reader.firestore,
              reader.currentUid,
            ).acknowledge(
              uid: uid,
              familyId: config['familyId'] as String,
              epoch: config['epoch'] as String,
              items: items,
              allowRequest: allowRequest,
            ),
      );

  Future<Map<String, dynamic>> _fetchMessageStates(
    String target,
    List<String> ids,
  ) => _withChatAccess((reader, config, allowRequest) {
    final id = FirestoreFamilyChatReads.conversations(uid, config)[target];
    if (id == null) return Future.value({'messages': <Object>[]});
    return reader.fetchMessageStates(
      uid: uid,
      familyId: config['familyId'] as String,
      ids: ids,
      policy: config['policy'] as Map,
      conversationId: id,
      config: config,
      allowRequest: allowRequest,
    );
  });

  Future<Map<String, dynamic>> _fetchMessages(Map<String, Object?> request) =>
      _withChatAccess(
        (reader, config, allowRequest) => reader.fetchPage(
          uid: uid,
          config: config,
          request: request,
          serverNow: serverNow,
          allowRequest: allowRequest,
        ),
      );

  Future<Map<String, dynamic>> _fetchConversations(String after) =>
      _withChatAccess(
        (reader, config, allowRequest) => reader.fetchConversations(
          uid: uid,
          config: config,
          after: after,
          serverNow: serverNow,
          allowRequest: allowRequest,
        ),
      );

  bool isLoadingHistory(String target) =>
      busy && !_historySyncedTargets.contains(target);

  bool showingOlder(String target) => _before.containsKey(target);
  Future<List<Map<String, dynamic>>> _readHistory(
    String scope,
    String target,
  ) async {
    final rows = await db.messages(
      scope,
      target,
      before: _before[target],
      beforeId: _beforeId[target],
    );
    final first = rows.firstOrNull;
    final sequence = first?['sequence'] as int?;
    final id = first?['id'] as String?;
    final cursor = sequence == null ? null : (sequence, id);
    if (!_before.containsKey(target) &&
        cursor != null &&
        _latestFirst[target] != cursor) {
      _latestFirst[target] = cursor;
      _olderCursor[target] = cursor.$1;
      if (id == null) {
        _olderCursorId.remove(target);
      } else {
        _olderCursorId[target] = id;
      }
    }
    final current = config;
    final visible = chatReader == null || current == null || target == 'family'
        ? rows
        : rows
              .where(
                (row) => FirestoreFamilyChatReads.matchesCurrentFamilyChatPeer(
                  row,
                  current,
                  uid,
                ),
              )
              .toList();
    if (scope == this.scope) {
      for (final row in visible) {
        final id = row['id'];
        if (row['senderUid'] == uid && _directPending[id]?['scope'] == scope) {
          _directPending.remove(id);
        }
      }
    }
    return visible;
  }

  Future<void> loadHistory(String target, {bool latest = false}) {
    final revision = (_pageRevisions[target] ?? 0) + 1;
    _pageRevisions[target] = revision;
    return _serial(() async {
      if (!await _mayWrite()) return;
      final currentScope = scope!;
      final boundary =
          _olderCursor[target] ??
          _history[target]?.firstOrNull?['sequence'] as int?;
      if (!latest && boundary == null) return;
      final first = _history[target]?.firstOrNull;
      final boundaryId = _olderCursorId[target] ?? first?['id'] as String?;
      final result = await _fetchMessages({
        'targetUid': target,
        if (latest) 'latest': true else 'before': boundary,
        if (!latest && boundaryId != null) 'beforeId': boundaryId,
      });
      if (!enabled ||
          scope != currentScope ||
          _pageRevisions[target] != revision) {
        return;
      }
      final committed = await _write(currentScope, () async {
        if (_pageRevisions[target] != revision) return false;
        for (final value in result['messages'] as List) {
          final message = Map<String, dynamic>.from(value as Map);
          final saved = await db.saveMessage(
            currentScope,
            target,
            message,
            serverNow: serverNow,
          );
          if (saved &&
              message['senderUid'] != uid &&
              (message['receipts'] as Map?)?[uid]?['deliveredAt'] == null) {
            await db.queueReceipt(currentScope, message['id'] as String, false);
          }
        }
        return true;
      });
      if (committed != true) return;
      if (!enabled ||
          scope != currentScope ||
          _pageRevisions[target] != revision) {
        return;
      }
      if (latest) {
        _before.remove(target);
        _beforeId.remove(target);
      } else if ((result['messages'] as List).isNotEmpty) {
        _before[target] = boundary!;
        if (boundaryId != null) {
          _beforeId[target] = boundaryId;
        } else {
          _beforeId.remove(target);
        }
      }
      final scanned = result['oldestCursor'] as int?;
      _history[target] = await _readHistory(currentScope, target);
      if (scanned != null && scanned > 0) {
        _olderCursor[target] = scanned;
        final id = result['oldestCursorId'] as String?;
        if (id == null) {
          _olderCursorId.remove(target);
        } else {
          _olderCursorId[target] = id;
        }
      }
      _unread = await db.unread(currentScope, uid);
      _notify();
      _scheduleReceiptFlush(currentScope);
    });
  }

  final _pending = <String, List<Map<String, dynamic>>>{};
  final _drafts = <String, String>{};
  final _draftEdits = <String, FamilyChatDraftEdit>{};
  final _expiredDrafts = <String>{};
  final _draftRevisions = <String, int>{};
  List<Map<String, dynamic>> threads = [];
  Map<String, dynamic>? _shortcuts;
  Map<String, dynamic>? _shortcutEdit;
  String _guardStamp =
      '${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}';
  Future<String?> _disableBackground() async {
    _serverVerified = false;
    _cachedComposerScope = null;
    _cancelQueuedRetry(reset: true);
    final stamp = _guardStamp;
    _guardStamp = _shortcutEditId();
    String? version;
    final ids = await db.deactivateChat(
      expectedStamp: stamp,
      onBlocked: (value) => version = value,
    );
    await FamilyChatNotificationPlatform.cancel(
      db,
      ids,
      keepTrying: () => !_disposed,
    );
    return version;
  }

  String _shortcutEditId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}';

  bool get shortcutPending => enabled && _shortcutEdit != null;
  bool get shortcutConflict =>
      shortcutPending && _shortcutEdit?['conflict'] == true;
  List<Map<String, dynamic>>? get shortcuts {
    final raw = _shortcutEdit?['items'] ?? _shortcuts?['items'];
    if (!enabled || raw == null) return null;
    final items = (raw as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    final order = _shortcutEdit != null
        ? items.map((item) => item['id']).toList()
        : _shortcuts!['order'] as List? ?? [];
    int rank(Map item) {
      final index = order.indexOf(item['id']);
      return index < 0 ? order.length : index;
    }

    items.sort((a, b) => rank(a).compareTo(rank(b)));
    return items;
  }

  Future<void> _fetchShortcuts(String currentScope) async {
    final next = await _withChatAccess(
      (reader, config, allowRequest) => reader.fetchShortcuts(
        uid: uid,
        familyId: config['familyId'] as String,
        epoch: config['epoch'] as String,
        canShareQuestions: isCaregiver,
        allowRequest: allowRequest,
      ),
    ).timeout(const Duration(seconds: 2));
    if (!enabled || scope != currentScope) return;
    if (!await _store(
      currentScope,
      () => db.setMetadata('shortcuts:$currentScope', next),
    )) {
      return;
    }
    if (enabled && scope == currentScope) _shortcuts = next;
  }

  Future<void> saveShortcuts(
    List<Map<String, dynamic>> items, {
    bool orderOnly = false,
  }) => _local(() async {
    if (!await _mayWrite()) throw StateError('Chat unavailable');
    final currentScope = scope!;
    final previous = await db.metadata('shortcutEdit:$currentScope');
    final edit = {
      'id': _shortcutEditId(),
      'items': items,
      'version': (previous?['version'] as int? ?? 0) + 1,
      'baseRevision': previous?['baseRevision'] ?? _shortcuts?['revision'] ?? 0,
      'baseOrderRevision':
          previous?['baseOrderRevision'] ?? _shortcuts?['orderRevision'] ?? 0,
      'orderOnly':
          orderOnly &&
          _shortcuts?['items'] != null &&
          (previous == null ||
              previous['orderOnly'] == true ||
              previous['phase'] == 'order'),
      'phase': 'library',
      'conflict': previous?['conflict'] == true,
      'createdAt': serverNow,
    };
    final saved = await _write(currentScope, () async {
      await db.setMetadata('shortcutEdit:$currentScope', edit);
      return true;
    });
    if (saved != true) throw StateError('Chat unavailable');
    if (!enabled || scope != currentScope) return;
    _shortcutEdit = edit;
    _notify();
    _scheduleShortcutSync(currentScope);
  });

  Future<void> resolveShortcutConflict({required bool keepMine}) =>
      _local(() async {
        if (!await _mayWrite() || _shortcutEdit == null) return;
        final currentScope = scope!;
        await _write(currentScope, () async {
          if (keepMine) {
            _shortcutEdit = {
              ..._shortcutEdit!,
              'id': _shortcutEditId(),
              'version': (_shortcutEdit!['version'] as int) + 1,
              'baseRevision': _shortcuts?['revision'] ?? 0,
              'baseOrderRevision': _shortcuts?['orderRevision'] ?? 0,
              'phase': 'library',
              'orderOnly': false,
              'conflict': false,
            };
            await db.setMetadata('shortcutEdit:$currentScope', _shortcutEdit!);
          } else {
            await db.customStatement('DELETE FROM chat_metadata WHERE key=?', [
              'shortcutEdit:$currentScope',
            ]);
            _shortcutEdit = null;
          }
          await db.customStatement('DELETE FROM chat_metadata WHERE key=?', [
            'shortcutAttempt:$currentScope',
          ]);
          return true;
        });
        _notify();
        _scheduleShortcutSync(currentScope);
      });

  void _scheduleShortcutSync(String currentScope) {
    final stamp = _guardStamp;
    final key = (currentScope, stamp);
    if (!_shortcutSyncQueued.add(key)) {
      _shortcutSyncAgain.add(key);
      return;
    }
    bool valid() =>
        serverVerified && scope == currentScope && _guardStamp == stamp;
    unawaited(
      _serial(() async {
        try {
          do {
            _shortcutSyncAgain.remove(key);
            if (!valid()) return;
            try {
              await _syncShortcuts(currentScope);
            } on CallableFailure catch (failure) {
              if (valid() && failure.rejectionCode == 'invalid-argument') {
                final edit = await db.metadata('shortcutEdit:$currentScope');
                if (edit != null)
                  await _shortcutProgress(currentScope, edit, conflict: true);
              }
            } catch (_) {
              // Keep confirmed library and pending edits for the next sync.
            }
          } while (valid() && _shortcutSyncAgain.contains(key));
        } finally {
          _shortcutSyncQueued.remove(key);
          _shortcutSyncAgain.remove(key);
          if (active && scope == currentScope) _notify();
        }
      }).catchError((Object _) {}),
    );
  }

  static String _canonical(dynamic value) {
    dynamic sorted(dynamic value) => value is Map
        ? {
            for (final key
                in (value.keys.map((key) => key.toString()).toList()..sort()))
              key: sorted(value[key]),
          }
        : value is List
        ? value.map(sorted).toList()
        : value;
    return jsonEncode(sorted(value));
  }

  Future<void> _shortcutProgress(
    String currentScope,
    Map edit, {
    int? libraryRevision,
    int? orderRevision,
    bool complete = false,
    bool conflict = false,
  }) => _local(() async {
    if (!enabled || scope != currentScope) return;
    await _store(currentScope, () async {
      final current = await db.metadata('shortcutEdit:$currentScope');
      if (current == null) return;
      if (complete && current['id'] == edit['id']) {
        await db.customStatement('DELETE FROM chat_metadata WHERE key=?', [
          'shortcutEdit:$currentScope',
        ]);
        _shortcutEdit = null;
      } else {
        if (libraryRevision != null &&
            current['baseRevision'] == edit['baseRevision']) {
          current['baseRevision'] = libraryRevision;
          if (current['id'] == edit['id']) current['phase'] = 'order';
        }
        if (orderRevision != null &&
            current['baseOrderRevision'] == edit['baseOrderRevision']) {
          current['baseOrderRevision'] = orderRevision;
        }
        if (conflict) current['conflict'] = true;
        await db.setMetadata('shortcutEdit:$currentScope', current);
        _shortcutEdit = current;
      }
    });
  });

  Future<void> _syncShortcuts(String currentScope) async {
    await _fetchShortcuts(currentScope);
    if (!await _mayWrite() || scope != currentScope) return;
    var edit = await db.metadata('shortcutEdit:$currentScope');
    if (edit == null || edit['conflict'] == true) return;
    final attempt = await db.metadata('shortcutAttempt:$currentScope');
    if (attempt != null) {
      final previous = Map<String, dynamic>.from(attempt['edit'] as Map);
      final library = attempt['phase'] == 'library';
      final base =
          previous[library ? 'baseRevision' : 'baseOrderRevision'] as int;
      final current =
          _shortcuts![library ? 'revision' : 'orderRevision'] as int;
      final desired = library
          ? previous['items']
          : (previous['items'] as List).map((item) => item['id']).toList();
      final actual = _shortcuts![library ? 'items' : 'order'];
      if (current == base) {
        // Retry the exact uncertain snapshot before sending a newer local edit.
        edit = previous;
      } else if (current == base + 1 &&
          _canonical(desired) == _canonical(actual)) {
        await _shortcutProgress(
          currentScope,
          previous,
          libraryRevision: library ? current : null,
          orderRevision: library ? null : current,
          complete: !library,
        );
        await _clearShortcutAttempt(
          currentScope,
          previous,
          attempt['phase'] as String,
        );
        edit = await db.metadata('shortcutEdit:$currentScope');
        if (edit == null || !enabled || scope != currentScope) return;
      } else {
        await _shortcutProgress(currentScope, edit, conflict: true);
        return;
      }
    }
    final items = edit['items'] as List;
    final ids = items.map((item) => item['id']).toList();
    if (edit['orderOnly'] != true && edit['phase'] != 'order') {
      if (edit['baseRevision'] != _shortcuts!['revision']) {
        if (_canonical(items) != _canonical(_shortcuts!['items'])) {
          await _shortcutProgress(currentScope, edit, conflict: true);
          return;
        }
      } else {
        await _rememberShortcutAttempt(currentScope, edit, 'library');
        if (!await _mayWrite() || scope != currentScope) return;
        await _writeShortcuts(
          items,
          edit['baseRevision'] as int,
          orderOnly: false,
        ).timeout(const Duration(seconds: 2));
        if (!enabled || scope != currentScope) return;
        _shortcuts = {
          ..._shortcuts!,
          'items': items,
          'revision': (edit['baseRevision'] as int) + 1,
        };
        if (!await _store(
          currentScope,
          () => db.setMetadata('shortcuts:$currentScope', _shortcuts!),
        )) {
          return;
        }
      }
      await _shortcutProgress(
        currentScope,
        edit,
        libraryRevision: _shortcuts!['revision'] as int,
      );
      await _clearShortcutAttempt(currentScope, edit, 'library');
      if (!enabled || scope != currentScope) return;
      final latest = await db.metadata('shortcutEdit:$currentScope');
      if (latest?['id'] != edit['id']) return;
      edit = latest!;
    }
    if (edit['baseOrderRevision'] != _shortcuts!['orderRevision']) {
      if (_canonical(ids) != _canonical(_shortcuts!['order'])) {
        await _shortcutProgress(currentScope, edit, conflict: true);
        return;
      }
    } else {
      await _rememberShortcutAttempt(currentScope, edit, 'order');
      if (!await _mayWrite() || scope != currentScope) return;
      await _writeShortcuts(
        ids,
        edit['baseOrderRevision'] as int,
        orderOnly: true,
      ).timeout(const Duration(seconds: 2));
      if (!enabled || scope != currentScope) return;
      _shortcuts = {
        ..._shortcuts!,
        'order': ids,
        'orderRevision': (edit['baseOrderRevision'] as int) + 1,
      };
      if (!await _store(
        currentScope,
        () => db.setMetadata('shortcuts:$currentScope', _shortcuts!),
      )) {
        return;
      }
    }
    await _shortcutProgress(
      currentScope,
      edit,
      orderRevision: _shortcuts!['orderRevision'] as int,
      complete: true,
    );
    await _clearShortcutAttempt(currentScope, edit, 'order');
  }

  Future<void> _rememberShortcutAttempt(
    String currentScope,
    Map edit,
    String phase,
  ) => _local(() async {
    if (!enabled || scope != currentScope) return;
    await _store(
      currentScope,
      () => db.setMetadata('shortcutAttempt:$currentScope', {
        'edit': edit,
        'phase': phase,
      }),
    );
  });
  Future<void> _clearShortcutAttempt(
    String currentScope,
    Map edit,
    String phase,
  ) => _local(() async {
    if (!enabled || scope != currentScope) return;
    final attempt = await db.metadata('shortcutAttempt:$currentScope');
    if (attempt?['edit']?['id'] == edit['id'] && attempt?['phase'] == phase) {
      await _store(
        currentScope,
        () => db.customStatement('DELETE FROM chat_metadata WHERE key=?', [
          'shortcutAttempt:$currentScope',
        ]),
      );
    }
  });

  int get serverNow {
    final wall = clock().millisecondsSinceEpoch + _serverOffset;
    final monotonic = (_serverAnchor ?? wall) + _elapsed.elapsedMilliseconds;
    _timeHighWatermark = [
      _timeHighWatermark,
      wall,
      monotonic,
    ].reduce((a, b) => a > b ? a : b);
    return _timeHighWatermark;
  }

  bool get active => !_disposed && !_invalidated && isCurrentAccount();
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = Completer<T>();
    _operations = _operations.then((_) async {
      try {
        result.complete(await action());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  Future<T> _local<T>(Future<T> Function() action) {
    final result = Completer<T>();
    _draftOperations = _draftOperations.catchError((Object _) {}).then((
      _,
    ) async {
      try {
        result.complete(await action());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  bool get enabled =>
      active &&
      !_suspended &&
      config?['account']?['enabled'] == true &&
      config?['policy']?['enabled'] == true;
  bool get serverVerified => _serverVerified && enabled;
  bool get canQueueComposer =>
      enabled &&
      !historyClearPending &&
      scope != null &&
      (serverVerified ||
          _cachedComposerScope == scope &&
              _cachedDraftVersion != null &&
              clock().millisecondsSinceEpoch >=
                  (config?['_observedLocalAt'] as int? ?? 0));

  Future<bool> _localAdmission() async {
    if (!active) return false;
    try {
      return (localDeviceAdmission == null ||
              await localDeviceAdmission!(uid)) &&
          active &&
          await db.fence.accountRevocation(uid) == null &&
          active;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _remoteAdmission() async =>
      await _localAdmission() &&
      (deviceAdmission == null || await deviceAdmission!(uid)) &&
      await _localAdmission();

  Future<bool> _mayWrite() async {
    if (!active || !serverVerified || scope == null) return false;
    if (!await _localAdmission()) return false;
    if (!active || !serverVerified || scope == null) return false;
    final expectedScope = scope!;
    final stamp = _guardStamp;
    final guard = await db.fence.read();
    return active &&
        serverVerified &&
        scope == expectedScope &&
        _guardStamp == stamp &&
        guard['enabled'] == true &&
        guard['uid'] == uid &&
        guard['scope'] == expectedScope &&
        guard['stamp'] == stamp &&
        await db.historyAllows(expectedScope, _historyMinimum) &&
        active &&
        scope == expectedScope &&
        _guardStamp == stamp;
  }

  Future<T?> _write<T>(String currentScope, Future<T> Function() action) async {
    final stamp = _guardStamp;
    if (!await _mayWrite()) return null;
    if (scope != currentScope || stamp != _guardStamp) return null;
    final expected = {
      'uid': uid,
      'scope': currentScope,
      'stamp': stamp,
      'historyGeneration': _historyMinimum,
    };
    return db.withChatGuard(expected, () async {
      if (!active ||
          !serverVerified ||
          scope != expected['scope'] ||
          _guardStamp != expected['stamp']) {
        throw StateError('Chat unavailable');
      }
      return action();
    });
  }

  Future<bool> _store(
    String currentScope,
    Future<void> Function() action,
  ) async =>
      await _write(currentScope, () async {
        await action();
        return true;
      }) ==
      true;

  List<Map<String, dynamic>> get members => (config?['members'] as List? ?? [])
      .map((v) => Map<String, dynamic>.from(v as Map))
      .toList();
  bool get isCaregiver =>
      members.any((v) => v['uid'] == uid && v['role'] == 'managingCaregiver');
  bool get isChild =>
      members.any((v) => v['uid'] == uid && v['role'] == 'child');
  String name(String id) => id == 'family'
      ? 'Rodzina'
      : members.where((v) => v['uid'] == id).firstOrNull?['displayName']
                as String? ??
            threads
                    .where((v) => v['targetUid'] == id)
                    .firstOrNull?['displayName']
                as String? ??
            id;
  List<String> get targets => [
    ...members
        .where((v) => v['uid'] != uid && (v['role'] == 'child' || !isCaregiver))
        .map((v) => v['uid'] as String),
    'family',
  ];
  List<Map<String, dynamic>> messages(String target) =>
      !enabled || !targets.contains(target)
      ? const []
      : [
          for (final row in _history[target] ?? const [])
            if ((row['historyGeneration'] as int? ?? 0) >= _historyMinimum) row,
          ...?_pending[target],
          for (final row in _directPending.values)
            if (row['scope'] == scope &&
                row['targetUid'] == target &&
                row['historyGeneration'] == _historyMinimum)
              row,
        ];
  String draft(String target) => enabled ? _drafts[target] ?? '' : '';
  bool draftWasExpired(String target) =>
      enabled && _expiredDrafts.contains(target);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _refreshUnread() async {
    final currentScope = scope;
    final generation = _generation;
    if (currentScope == null || !enabled || !active) return;
    try {
      final unread = await db.unread(currentScope, uid);
      if (active &&
          enabled &&
          scope == currentScope &&
          _generation == generation &&
          !mapEquals(_unread, unread)) {
        _unread = unread;
        _notify();
      }
    } catch (error) {
      if (active) {
        Log.w('FamilyChatPush', 'Unread refresh failed (${error.runtimeType})');
      }
    }
  }

  void setForeground(bool foreground, {bool chatVisible = true}) {
    final resumed = foreground && !_appForeground;
    final chatOpened = chatVisible && (!_chatVisible || resumed);
    _appForeground = foreground;
    _chatVisible = chatVisible;
    unawaited(_updateInboxWatch().catchError((Object _) {}));
    if (!foreground || !active) {
      _cancelQueuedRetry(reset: true);
      return;
    }
    // An Android reply action may run in a different isolate.
    if (resumed) unawaited(_refreshUnread());
    if (chatVisible) {
      _cancelQueuedRetry(reset: true);
      unawaited(synchronize(enqueueAgain: chatOpened));
    } else if (resumed) {
      resumeQueuedSends();
    } else {
      _scheduleQueuedRetry();
    }
  }

  void _stopInboxWatch() {
    _stopDirectWatch();
    _stopInboxSummaryWatch();
    _stopRosterWatch();
    _retentionBoundary?.cancel();
    _retentionBoundary = null;
  }

  void _stopRosterWatch() {
    _watchedRosterScope = null;
    final subscription = _rosterSubscription;
    _rosterSubscription = null;
    unawaited(subscription?.cancel());
  }

  void _watchRoster(String currentScope, String familyId) {
    final reader = chatReader;
    if (reader == null || _watchedRosterScope == currentScope) return;
    _stopRosterWatch();
    _watchedRosterScope = currentScope;
    _rosterSubscription = reader
        .watchRoster(uid: uid, familyId: familyId)
        .listen(
          (_) {
            if (_watchedRosterScope == currentScope &&
                active &&
                serverVerified) {
              unawaited(synchronize(enqueueAgain: true));
            }
          },
          onError: (Object error) {
            if (_watchedRosterScope == currentScope) _stopRosterWatch();
          },
        );
  }

  void _stopInboxSummaryWatch() {
    _watchedInboxScope = null;
    final subscription = _inboxSubscription;
    _inboxSubscription = null;
    unawaited(subscription?.cancel());
  }

  void _stopDirectWatch() {
    _directWatchGeneration++;
    _directReceiveQueued = false;
    _directReceiveRows.clear();
    _directRetry?.cancel();
    _directRetry = null;
    final subscription = _directSubscription;
    _directSubscription = null;
    _directWatchKey = null;
    unawaited(subscription?.cancel());
  }

  String _directKey(String currentScope, Map<String, dynamic> current) =>
      jsonEncode([
        currentScope,
        _historyMinimum,
        current['policy']?['revision'],
        for (final member in (current['members'] as List).cast<Map>())
          [member['uid'], member['epoch']],
      ]);

  void _watchDirectMessages(String currentScope, Map<String, dynamic> current) {
    final reader = chatReader;
    if (reader == null) return;
    final key = _directKey(currentScope, current);
    if (_directWatchKey == key) return;
    _stopDirectWatch();
    _directWatchKey = key;
    final generation = _directWatchGeneration;
    _directSubscription = reader
        .watchDirectMessages(uid: uid, config: current, serverNow: serverNow)
        .listen(
          (rows) {
            if (generation != _directWatchGeneration || _directWatchKey != key)
              return;
            for (final row in rows) {
              _directReceiveRows['${row['conversationId']}/${row['id']}'] = row;
            }
            _queueDirectReceive(currentScope, key, generation);
          },
          onError: (Object error) {
            if (_directWatchKey == key) _stopDirectWatch();
            Log.w(
              'FamilyChat',
              'Direct message watch failed (${error.runtimeType})',
            );
          },
        );
  }

  void _queueDirectReceive(String currentScope, String key, int generation) {
    if (_directReceiveQueued || _directReceiveRows.isEmpty) return;
    _directReceiveQueued = true;
    unawaited(
      _serial(() async {
        if (_directWatchGeneration != generation || _directWatchKey != key)
          return;
        final rows = _directReceiveRows.values.toList(growable: false);
        _directReceiveRows.clear();
        try {
          await _receiveDirectMessages(currentScope, key, generation, rows);
        } finally {
          if (_directWatchGeneration == generation && _directWatchKey == key) {
            _directReceiveQueued = false;
            _queueDirectReceive(currentScope, key, generation);
          }
        }
      }).catchError((Object _) {}),
    );
  }

  void _retryDirectWatch(String currentScope) {
    _stopDirectWatch();
    if (!active ||
        !_appForeground ||
        scope != currentScope ||
        _directRetryAttempts >= _queuedRetryDelays.length)
      return;
    final generation = _generation;
    _directRetry = Timer(_queuedRetryDelays[_directRetryAttempts++], () {
      _directRetry = null;
      if (active &&
          _appForeground &&
          scope == currentScope &&
          _generation == generation) {
        unawaited(synchronize(enqueueAgain: true).catchError((Object _) {}));
      }
    });
  }

  Future<void> _receiveDirectMessages(
    String currentScope,
    String key,
    int watchGeneration,
    List<Map<String, dynamic>> rows,
  ) async {
    bool valid() =>
        active &&
        serverVerified &&
        scope == currentScope &&
        _directWatchKey == key &&
        _directWatchGeneration == watchGeneration;
    if (!valid()) return;
    if (!await _remoteAdmission()) {
      if (valid()) _retryDirectWatch(currentScope);
      return;
    }
    if (!valid()) return;
    _directRetryAttempts = 0;
    final touched = <String>{};
    final incoming = <String, List<Map<String, dynamic>>>{};
    if (!await _store(currentScope, () async {
      for (final row in rows) {
        final id = row['id'] as String;
        final sender = row['senderUid'] as String;
        final target = row['conversationId'] == 'family'
            ? 'family'
            : sender == uid
            ? row['targetUid'] as String
            : sender;
        final saved = await db.saveMessage(
          currentScope,
          target,
          row,
          serverNow: serverNow,
        );
        if (!saved) continue;
        _directPending.remove(id);
        touched.add(target);
        if (sender != uid && row['receipts']?[uid]?['deliveredAt'] == null) {
          await db.queueReceipt(currentScope, id, false);
          if (_appForeground &&
              notificationPresenter != null &&
              !_chatVisible) {
            incoming.putIfAbsent(target, () => []).add(row);
          }
        }
      }
    })) {
      return;
    }
    for (final target in touched) {
      if (!valid()) return;
      _history[target] = await _readHistory(currentScope, target);
    }
    if (!valid()) return;
    _unread = await db.unread(currentScope, uid);
    _notify();
    for (final entry in incoming.entries) {
      if (!valid()) return;
      await _presentSyncedMessages(currentScope, entry.key, entry.value);
    }
    await _flushReceipts(currentScope, valid);
  }

  Future<void> _updateInboxWatch() async {
    final watch = inboxUpdates ?? chatReader?.watchInbox;
    final current = config;
    final currentScope = scope;
    if (!_appForeground ||
        !active ||
        !serverVerified ||
        current == null ||
        currentScope == null) {
      _stopInboxWatch();
      return;
    }
    if (_directWatchKey == _directKey(currentScope, current) &&
        _watchedRosterScope == currentScope &&
        (!_chatVisible ||
            watch == null ||
            _watchedInboxScope == currentScope)) {
      if (!_chatVisible || watch == null) _stopInboxSummaryWatch();
      _scheduleRetentionBoundary();
      return;
    }
    // Opening/reopening a server subscription is a remote read, unlike saving
    // a draft or receipt locally. Do not use cached local authorization.
    final generation = _generation;
    final stamp = _guardStamp;
    if (!await _remoteAdmission() ||
        !active ||
        !serverVerified ||
        !_appForeground ||
        scope != currentScope ||
        _generation != generation ||
        _guardStamp != stamp) {
      if (scope == currentScope && _generation == generation) _stopInboxWatch();
      return;
    }
    _watchDirectMessages(currentScope, current);
    _watchRoster(currentScope, current['familyId'] as String);
    if (!_chatVisible || watch == null) {
      _stopInboxSummaryWatch();
      _scheduleRetentionBoundary();
      return;
    }
    if (_watchedInboxScope == currentScope) {
      _scheduleRetentionBoundary();
      return;
    }
    _stopInboxSummaryWatch();
    _watchedInboxScope = currentScope;
    _inboxSubscription =
        watch(
          uid: uid,
          familyId: current['familyId'] as String,
          epoch: current['epoch'] as String,
        ).listen(
          (_) {
            if (_watchedInboxScope == currentScope &&
                active &&
                serverVerified) {
              unawaited(synchronize(enqueueAgain: true));
            }
          },
          onError: (Object failure) {
            if (_watchedInboxScope == currentScope) _stopInboxSummaryWatch();
          },
        );
    _scheduleRetentionBoundary();
  }

  void _scheduleRetentionBoundary() {
    _retentionBoundary?.cancel();
    final policy = config?['policy'] as Map?;
    if (policy == null ||
        !_appForeground ||
        (_directWatchKey == null && _watchedInboxScope == null)) {
      return;
    }
    final now = serverNow;
    var deadline = familyChatCycleDeadline(policy, now);
    for (final message in _directPending.values) {
      final pendingDeadline = message['expiresAt'] as int?;
      if (pendingDeadline != null &&
          (deadline == null || pendingDeadline < deadline)) {
        deadline = pendingDeadline;
      }
    }
    if (deadline == null) return;
    _retentionBoundary = Timer(Duration(milliseconds: deadline - now), () {
      unawaited(
        _serial(() async {
          await _localPurge();
          if (active && _appForeground) {
            _notify();
            _scheduleRetentionBoundary();
          }
        }),
      );
    });
  }

  void focusConversation(String target) {
    if (_focusedConversation == target) return;
    _focusedConversation = target;
    if (_chatVisible && !_historySyncedTargets.contains(target)) {
      scheduleMicrotask(() {
        if (active && _chatVisible && _focusedConversation == target) {
          unawaited(synchronize(enqueueAgain: true));
        }
      });
    }
  }

  /// The single bounded retry lifecycle covers sendable outbox work and
  /// durable ACKs left by a transient failure. Terminal or expired outbox rows
  /// and outcome markers never count, so they cannot keep it spinning.
  bool get _hasRetryableWork => _hasQueuedSends || _receiptsPending;
  bool get _canRetryQueuedSends =>
      _appForeground && enabled && _hasRetryableWork;

  void _cancelQueuedRetry({bool reset = false}) {
    _queuedRetry?.cancel();
    _queuedRetry = null;
    if (reset) _queuedRetryAttempts = 0;
  }

  /// An app resume or a network reconnect starts a new retry window.
  ///
  /// Another isolate (RemoteInput reply on Home) may have queued signed work
  /// in the shared database that this session has not loaded, so when no
  /// retryable work is known in memory, one outbox reload decides. Bounded:
  /// one DB read per resume/reconnect, no timer, no polling.
  void resumeQueuedSends() {
    if (!_appForeground ||
        !active ||
        scope == null ||
        config?['account']?['enabled'] != true ||
        config?['policy']?['enabled'] != true) {
      return;
    }
    if (_hasRetryableWork) {
      _cancelQueuedRetry(reset: true);
      unawaited(synchronize());
      return;
    }
    final currentScope = scope!;
    final generation = _generation;
    unawaited(
      () async {
        await _reloadPending(currentScope);
        if (!_appForeground ||
            !active ||
            scope != currentScope ||
            generation != _generation ||
            !_hasRetryableWork) {
          return;
        }
        _cancelQueuedRetry(reset: true);
        await synchronize();
      }().catchError((Object _) {}),
    );
  }

  void _scheduleQueuedRetry() {
    if (!_canRetryQueuedSends) {
      _cancelQueuedRetry(reset: true);
      return;
    }
    if (_chatVisible ||
        busy ||
        _queuedRetry != null ||
        _queuedRetryAttempts >= _queuedRetryDelays.length) {
      return;
    }
    _queuedRetry = Timer(_queuedRetryDelays[_queuedRetryAttempts], () {
      _queuedRetry = null;
      if (!_canRetryQueuedSends || _chatVisible) return;
      _queuedRetryAttempts++;
      unawaited(synchronize());
    });
  }

  Map<String, dynamic> _historyState = {};
  int get _historyMinimum => _historyState['minimum'] as int? ?? 0;
  bool get historyClearPending => _historyState['intent'] != null;
  bool get historyClearConflict => _historyState['conflict'] == true;
  bool get canClearHistory =>
      serverVerified &&
      !historyClearPending &&
      (config?['historyGeneration'] as int? ?? 0) >= _historyMinimum;

  void _adoptHistory(Map<String, dynamic> state) {
    final previous = _historyMinimum;
    if ((state['minimum'] as int? ?? 0) < previous) return;
    _historyState = state;
    if (_historyMinimum <= previous) return;
    _generation++;
    _history.clear();
    _directPending.clear();
    _historySyncedTargets.clear();
    _before.clear();
    _beforeId.clear();
    _olderCursor.clear();
    _olderCursorId.clear();
    _latestFirst.clear();
    _pageRevisions.clear();
    _unread = {'count': 0};
    threads = [];
  }

  void reconcileConfirmedScope(Map<String, dynamic> confirmed) {
    if (!active || confirmed['uid'] != uid) return;
    final nextScope = jsonEncode([
      uid,
      confirmed['familyId'],
      confirmed['epoch'],
    ]);
    if (scope != null && scope != nextScope) {
      unawaited(invalidate(preserveHistory: true));
    }
  }

  /// Settings can confirm a remote clear before the next conversation poll.
  void reconcileConfirmedHistory(Map<String, dynamic> confirmed) {
    final generation = confirmed['historyGeneration'];
    if (!enabled ||
        confirmed['uid'] != uid ||
        scope != jsonEncode([uid, confirmed['familyId'], confirmed['epoch']]) ||
        generation is! int ||
        generation <= _historyMinimum) {
      return;
    }
    _adoptHistory({
      ..._historyState,
      'minimum': generation,
      'confirmed': generation,
    });
    _notify();
    unawaited(synchronize(enqueueAgain: true));
  }

  /// Capture the version shown before confirmation and persist one intent.
  Future<void> clearHistory(String confirmedScope, int expectedGeneration) =>
      _local(() async {
        if (!canClearHistory ||
            scope != confirmedScope ||
            (config?['historyGeneration'] as int? ?? 0) != expectedGeneration) {
          throw StateError('Chat history changed');
        }
        final state = await _write(
          confirmedScope,
          () => db.beginHistoryClear(
            confirmedScope,
            expectedGeneration,
            _shortcutEditId(),
          ),
        );
        if (state == null || !active || scope != confirmedScope) {
          throw StateError('Chat unavailable');
        }
        _adoptHistory(state);
        await _reloadPending(confirmedScope);
        _notify();
        unawaited(synchronize(enqueueAgain: true));
      });

  Future<void> _presentQueuedIncoming(String currentScope) async {
    if (!_appForeground || notificationPresenter == null) return;
    for (final receipt in await db.receipts(currentScope)) {
      if (!enabled || scope != currentScope) return;
      if (receipt.read<int>('is_read') != 0) continue;
      final message = await db.message(
        currentScope,
        receipt.read<String>('id'),
      );
      if (message == null || message['senderUid'] == uid) continue;
      final participants = message['participants'] as Map?;
      final target = message['conversationId'] == 'family'
          ? 'family'
          : participants?.keys
                .whereType<String>()
                .where((id) => id != uid)
                .singleOrNull;
      if (target != null) {
        await _presentSyncedMessages(currentScope, target, [message]);
      }
    }
  }

  Future<void> _presentSyncedMessages(
    String currentScope,
    String target,
    List<Map<String, dynamic>> messages,
  ) async {
    final guard = await db.activeChat();
    final currentConfig = config;
    if (guard['scope'] != currentScope ||
        guard['uid'] != uid ||
        currentConfig == null) {
      return;
    }
    final worker = FamilyChatBackground(
      db: db,
      presenter: notificationPresenter!,
      deviceAdmission: deviceAdmission,
      currentUid: () => active && enabled && scope == currentScope ? uid : null,
      shouldPresent: (_) =>
          _appForeground && !(isChatVisible?.call() ?? _chatVisible),
    );
    final elapsedAtSync = _elapsed.elapsedMilliseconds;
    final notificationConfig = {...currentConfig, 'serverTime': serverNow};
    for (final message in messages) {
      try {
        await worker.presentIncoming(
          FamilyChatPushView(
            {...guard, 'historyGeneration': message['historyGeneration'] ?? 0},
            notificationConfig,
            message,
            target,
            elapsedMilliseconds: () =>
                _elapsed.elapsedMilliseconds - elapsedAtSync,
          ),
        );
      } catch (error) {
        Log.w(
          'FamilyChatPush',
          'Sync presentation failed (${error.runtimeType})',
        );
      }
    }
  }

  Future<void> _cancelClearedNotices(String currentScope) async {
    await db.markLocallyReadNotificationsForCancellation(currentScope);
    final notices = await db.historyCancellationIntents(currentScope);
    if (notices.isEmpty) return;
    await FamilyChatNotificationPlatform.cancel(
      db,
      notices,
      keepTrying: () => false,
      operation: notificationPresenter?.cancel,
    );
  }

  Future<bool> _retryHistoryClear(String currentScope) async {
    final intent = _historyState['intent'] as Map<String, dynamic>?;
    if (intent == null) return true;
    final operationId = intent['operationId'] as String;
    final stamp = _guardStamp;
    if (!await _mayWrite() || scope != currentScope) return false;
    int? generation;
    try {
      final result = await _clearHistory(intent);
      generation = result['generation'] as int?;
      if (generation != (intent['expectedGeneration'] as int) + 1) {
        throw StateError('Invalid history clear result');
      }
    } on CallableFailure catch (failure) {
      if (failure.rejectionCode != 'already-exists') rethrow;
    }
    if (!active || !enabled || scope != currentScope || stamp != _guardStamp) {
      return false;
    }
    final state = await _write(
      currentScope,
      () => db.finishHistoryClear(
        currentScope,
        operationId,
        generation: generation,
      ),
    );
    if (state == null || !active || scope != currentScope) return false;
    _adoptHistory(state);
    if (generation != null &&
        generation > (config?['historyGeneration'] as int? ?? 0)) {
      config = {...config!, 'historyGeneration': generation};
    }
    _notify();
    // A conflict requires a fresh config and a new explicit confirmation.
    return generation != null;
  }

  Future<void> start({bool foreground = false, bool chatVisible = false}) {
    _appForeground = foreground;
    _chatVisible = chatVisible;
    _notificationUnreadChanges ??= FamilyChatBackground.unreadChanges.listen((
      changedScope,
    ) {
      if (scope == changedScope) unawaited(_refreshUnread());
    });
    return _serial(_start);
  }

  Future<void> _start() async {
    _cachedDraftVersion = (await db.fence.read())['version'] as String;
    final cached = await db.metadata('account:$uid');
    if (!active) return;
    if (cached != null) {
      final cachedScope = jsonEncode([
        uid,
        cached['familyId'],
        cached['epoch'],
      ]);
      if (expectedScope != null && cachedScope != expectedScope) {
        // Discard stale cache from mismatched familyId or epoch.
      } else if (clock().millisecondsSinceEpoch <
          (cached['_observedLocalAt'] as int? ?? 0)) {
        config = cached;
        scope = cachedScope;
        _suspended = true;
        error = 'clock-uncertain';
      } else {
        _timeHighWatermark = cached['_lastServerNow'] as int? ?? 0;
        await _applyConfig(cached);
        final currentScope = scope;
        final guard = await db.fence.read();
        if (enabled &&
            currentScope != null &&
            cached['uid'] == uid &&
            cached['familyId'] is String &&
            cached['epoch'] is String &&
            guard['version'] == _cachedDraftVersion &&
            (guard['enabled'] != true ||
                guard['uid'] == uid && guard['scope'] == currentScope) &&
            await db.fence.accountRevocation(uid) == null &&
            active &&
            scope == currentScope) {
          _cachedComposerScope = currentScope;
        }
      }
    }
    await _synchronize();
  }

  Future<void> _applyConfig(
    Map<String, dynamic> next, {
    bool fresh = false,
    String? expectedGuardVersion,
  }) async {
    if (!active) return;
    if (!fresh) _serverVerified = false;
    final nextScope = jsonEncode([uid, next['familyId'], next['epoch']]);
    if (expectedScope != null && nextScope != expectedScope) {
      if (fresh) {
        // Authoritative server scope disagrees with the scope settings
        // admitted: hide the old scope now and abort the running sync. The
        // serialized cleanup is intentionally not awaited because this runs
        // inside _serial and awaiting it here would deadlock.
        unawaited(invalidate(preserveHistory: true));
      }
      return;
    }
    final observed = next['historyGeneration'] ?? 0;
    if (observed is! int || observed < 0 || observed >= 9007199254740991) {
      throw StateError('Invalid history generation');
    }
    if (scope != null && scope != nextScope) {
      expectedGuardVersion = await _disableBackground();
      final oldScope = scope!;
      _generation++;
      config = null;
      scope = null;
      _notify();
      await _draftOperations.catchError((Object _) {});
      await db.clearScope(oldScope);
      _historyState = {};
      _history.clear();
      _directPending.clear();
      _historySyncedTargets.clear();
      _before.clear();
      _beforeId.clear();
      _olderCursor.clear();
      _olderCursorId.clear();
      _latestFirst.clear();
      _pending.clear();
      _hasQueuedSends = false;
      _receiptsPending = false;
      _clearDraftState();
      _shortcuts = null;
      _shortcutEdit = null;
    }
    if (!active) return;
    if (config != null &&
        (config?['policy']?['revision'] != next['policy']?['revision'] ||
            config?['account']?['revision'] != next['account']?['revision'])) {
      await db.invalidateTickets(nextScope);
    }
    if (!active) return;
    // A different isolate may already have observed a newer generation.
    await _local(() async {
      final state = await db.observeHistoryGeneration(nextScope, observed);
      if (!active) return;
      if (fresh && observed < (state['confirmed'] as int? ?? 0)) {
        _adoptHistory(state);
        _notify();
        throw StateError('Stale history settings');
      }
      _adoptHistory(state);
    });
    if (!active) return;
    config = next;
    _directPending.removeWhere(
      (_, message) =>
          message['accountOffGeneration'] != _accountOffGeneration ||
          message['familyOffGeneration'] != _familyOffGeneration,
    );
    if (fresh) _suspended = false;
    scope = nextScope;
    if (fresh && next['serverTime'] is int) {
      _serverOffset =
          (next['serverTime'] as int) - clock().millisecondsSinceEpoch;
      _serverAnchor = next['serverTime'] as int;
      _elapsed.reset();
    } else {
      _serverOffset = next['_serverOffset'] as int? ?? 0;
      _serverAnchor = clock().millisecondsSinceEpoch + _serverOffset;
      _elapsed.reset();
    }
    if (!enabled) {
      await _disableBackground();
      _shortcuts = null;
      _shortcutEdit = null;
      await _draftOperations.catchError((Object _) {});
      await db.clearScope(nextScope, preserveHistory: true);
      _history.clear();
      _directPending.clear();
      _historySyncedTargets.clear();
      _pending.clear();
      _hasQueuedSends = false;
      _receiptsPending = false;
      _clearDraftState();
      threads = [];
    } else {
      _purgeDirectPending(next['policy'] as Map);
      await _local(() async {
        if (!enabled || scope != nextScope) return;
        final shortcuts = await db.metadata('shortcuts:$nextScope');
        final edit = await db.metadata('shortcutEdit:$nextScope');
        if (!enabled || scope != nextScope) return;
        _shortcuts = shortcuts;
        _shortcutEdit = edit;
      });
      final summary = await db.metadata('threads:$nextScope');
      final cachedThreads = (summary?['values'] as List? ?? [])
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      if (!active) return;
      threads = (summary?['historyGeneration'] as int? ?? 0) >= _historyMinimum
          ? cachedThreads
          : [];
      await db.applyRetention(nextScope, next['policy'] as Map);
      await db.purge(nextScope, serverNow);
      if (active && enabled && scope == nextScope) {
        await _cancelClearedNotices(nextScope);
      }
      for (final target in targets) {
        final revision = _draftRevisions[target] ?? 0;
        final messages = await _readHistory(nextScope, target);
        final draft = await db.draft(nextScope, target);
        if (!active) return;
        _history[target] = messages;
        if ((_draftRevisions[target] ?? 0) == revision &&
            !_draftEdits.containsKey(target)) {
          if ((_drafts[target] ?? '').isNotEmpty && draft.isEmpty) {
            _expiredDrafts.add(target);
          }
          _drafts[target] = draft;
        }
      }
      _unread = await db.unread(nextScope, uid);
      await _reloadPending(nextScope);
    }
    if (enabled &&
        fresh &&
        scope == nextScope &&
        expectedGuardVersion != null) {
      if (await db.fence.blocked()) {
        final pending = await db.cancellationIntents();
        await FamilyChatNotificationPlatform.cancel(
          db,
          pending,
          keepTrying: () => !_disposed,
        );
      }
      if (!enabled || scope != nextScope) return;
      final stamp = _guardStamp;
      final admitted = await db.activateChat(
        uid,
        nextScope,
        stamp,
        expectedGeneration: expectedGuardVersion,
        allowed: () => enabled && scope == nextScope && _guardStamp == stamp,
      );
      if (!admitted) {
        _serverVerified = false;
        config = null;
        scope = null;
        throw StateError('Chat admission changed');
      }
      _serverVerified = true;
      _cachedDraftVersion = null;
      _cachedComposerScope = null;
    }
    await _updateInboxWatch();
    if (active) _notify();
  }

  Future<void> synchronize({bool enqueueAgain = false}) {
    if (_syncQueued) {
      if (enqueueAgain) _syncAgain = true;
      return _operations;
    }
    if (!active) return Future.value();
    _syncQueued = true;
    return _serial(() async {
      try {
        do {
          _syncAgain = false;
          await _synchronize();
        } while (_syncAgain && active);
      } finally {
        _syncQueued = false;
      }
    });
  }

  Future<void> _localPurge() async {
    if (!active || scope == null || !enabled) return;
    final currentScope = scope!;
    _adoptHistory(await db.historyState(currentScope));
    if (!enabled || scope != currentScope) return;
    final policy = config!['policy'] as Map;
    _purgeDirectPending(policy);
    await db.applyRetention(currentScope, policy);
    await db.purge(currentScope, serverNow);
    if (!active || !enabled || scope != currentScope) return;
    await _cancelClearedNotices(currentScope);
    for (final target in targets) {
      _history[target] = await _readHistory(currentScope, target);
      final revision = _draftRevisions[target];
      final storedDraft = await db.draft(currentScope, target);
      if (!_draftEdits.containsKey(target) &&
          _draftRevisions[target] == revision) {
        if ((_drafts[target] ?? '').isNotEmpty && storedDraft.isEmpty) {
          _expiredDrafts.add(target);
        }
        _drafts[target] = storedDraft;
      }
    }
    _unread = await db.unread(currentScope, uid);
    await _reloadPending(currentScope);
    if (active) await _persistConfig();
  }

  void _purgeDirectPending(Map policy) {
    final now = serverNow;
    final floor = familyChatRetiredBefore(policy, now);
    _directPending.removeWhere((_, message) {
      final sentAt = message['sentAt'] as int;
      final originalDeadline = message['expiresAt'] as int?;
      final currentDeadline = familyChatMessageDeadline(policy, sentAt);
      return sentAt < floor ||
          (originalDeadline != null && originalDeadline <= now) ||
          (currentDeadline != null && currentDeadline <= now);
    });
  }

  Future<void> _persistConfig() async {
    if (scope == null) return;
    await _store(
      scope!,
      () => db.setMetadata('account:$uid', {
        ...config!,
        '_serverOffset': _serverOffset,
        '_lastServerNow': serverNow,
        '_observedLocalAt': clock().millisecondsSinceEpoch,
      }),
    );
  }

  Future<void> _synchronize() async {
    if (!active || busy) return;
    busy = true;
    _notify();
    var configVerified = false;
    var configApplied = false;
    var purgedBeforeNetwork = false;
    try {
      final previousScope = scope;
      if (previousScope != null && enabled) {
        _adoptHistory(await db.historyState(previousScope));
        final policy = config?['policy'] as Map?;
        if (policy != null && scope == previousScope) {
          _purgeDirectPending(policy);
          if (await db.hasDueRetention(previousScope, serverNow)) {
            await _localPurge();
            purgedBeforeNetwork = true;
          }
        }
      }
      if (!active) return;
      final generation = _generation;
      final guardVersion = (await db.fence.read())['version'] as String;
      final reader = chatReader;
      if (reader == null || !await _remoteAdmission()) {
        _stopInboxWatch();
        throw const CallableFailure('unavailable');
      }
      if (!active || generation != _generation) return;
      final next = await reader.fetchConfiguration(uid);
      if (!active || generation != _generation) return;
      configVerified = true;
      await _applyConfig(next, fresh: true, expectedGuardVersion: guardVersion);
      configApplied = true;
      if (!active) return;
      await _persistConfig();
      error = null;
      if (!enabled) return;
      final currentScope = scope!;
      final beforeClear = config?['historyGeneration'];
      if (!await _retryHistoryClear(currentScope)) return;
      if (config?['historyGeneration'] != beforeClear) await _persistConfig();
      final currentGeneration = _generation;
      bool valid() =>
          active &&
          scope == currentScope &&
          _generation == currentGeneration &&
          enabled;
      Future<void> flushOutbound() async {
        if (!_outboundPending || !valid()) return;
        _outboundPending = false;
        await _flush(currentScope, valid);
      }

      Future<bool> refreshHistory(String target) async {
        final savedCursor = await db.metadata('cursor:$currentScope:$target');
        var cursor = savedCursor?['value'] as int? ?? 0;
        var cursorId = savedCursor?['id'] as String?;
        (int, String?)? initialPageBoundary;
        for (var pageNumber = 0; pageNumber < 2 && valid(); pageNumber++) {
          await flushOutbound();
          if (!valid()) return false;
          final page = await _fetchMessages({
            'targetUid': target,
            if (cursor == 0) 'latest': true else 'after': cursor,
            if (cursor != 0 && cursorId != null) 'afterId': cursorId,
          });
          if (!valid()) return false;
          if (cursor == 0 && page['oldestCursor'] is int) {
            initialPageBoundary = (
              page['oldestCursor'] as int,
              page['oldestCursorId'] as String?,
            );
          }
          final rows = (page['messages'] as List).map(
            (v) => Map<String, dynamic>.from(v as Map),
          );
          final incoming = <Map<String, dynamic>>[];
          if (!await _store(currentScope, () async {
            for (final message in rows) {
              if (!await db.historyAllows(
                currentScope,
                message['historyGeneration'] as int? ?? 0,
              )) {
                continue;
              }
              final saved = await db.saveMessage(
                currentScope,
                target,
                message,
                serverNow: serverNow,
              );
              await db.complete(currentScope, message['id'] as String);
              if (saved &&
                  message['senderUid'] != uid &&
                  (message['receipts'] as Map?)?[uid]?['deliveredAt'] == null) {
                if (_appForeground && notificationPresenter != null) {
                  incoming.add(message);
                }
                await db.queueReceipt(
                  currentScope,
                  message['id'] as String,
                  false,
                );
              }
            }
            cursor = page['cursor'] as int;
            cursorId = page['cursorId'] as String?;
            await db.setMetadata('cursor:$currentScope:$target', {
              'value': cursor,
              if (cursorId != null) 'id': cursorId,
            });
          })) {
            return false;
          }
          if (incoming.isNotEmpty && valid()) {
            await _presentSyncedMessages(currentScope, target, incoming);
          }
          if (page['hasMore'] != true) break;
        }
        if (!valid()) return false;
        final history = await _readHistory(currentScope, target);
        if (!valid()) return false;
        if (initialPageBoundary case (
          final sequence,
          final id,
        ) when !_before.containsKey(target)) {
          _olderCursor[target] = sequence;
          if (id == null) {
            _olderCursorId.remove(target);
          } else {
            _olderCursorId[target] = id;
          }
        }
        _history[target] = history;
        final firstSync = _historySyncedTargets.add(target);
        if (firstSync || target == _focusedConversation) _notify();
        return true;
      }

      // New messages can be sent after the admission and history checks,
      // even when the current pass was originally a history refresh.
      await flushOutbound();
      await _presentQueuedIncoming(currentScope);
      if (!valid()) return;
      await _flushReceipts(currentScope, valid);
      final focus = _focusedConversation;
      final focusedTarget =
          _chatVisible && focus != null && targets.contains(focus)
          ? focus
          : null;
      if (focusedTarget != null && !await refreshHistory(focusedTarget)) return;
      final list = <Map<String, dynamic>>[];
      final cached = await db.metadata('threads:$currentScope');
      var summaryAt = cached?['summaryAt'] as int?;
      var after = '';
      while (valid()) {
        await flushOutbound();
        if (!valid()) return;
        final page = await _fetchConversations(after);
        if (!valid()) return;
        final scoped =
            page.containsKey('familyId') ||
            page.containsKey('epoch') ||
            page.containsKey('historyGeneration') ||
            page.containsKey('serverTime');
        if (scoped) {
          final observed = page['historyGeneration'];
          final time = page['serverTime'];
          if (page['familyId'] != config!['familyId'] ||
              page['epoch'] != config!['epoch'] ||
              (page['uid'] != null && page['uid'] != uid) ||
              observed is! int ||
              observed < 0 ||
              time is! int ||
              (summaryAt != null && time < summaryAt)) {
            return;
          }
          final expected = config!['historyGeneration'] as int? ?? 0;
          if (observed != expected) {
            if (observed > expected) {
              final state = await _write(
                currentScope,
                () => db.observeHistoryGeneration(currentScope, observed),
              );
              if (state != null && valid()) {
                _adoptHistory(state);
                _notify();
                unawaited(synchronize(enqueueAgain: true));
              }
            }
            return;
          }
          summaryAt = time;
        }
        for (final row in page['conversations'] as List) {
          final thread = Map<String, dynamic>.from(row as Map);
          if (!scoped || thread['hasUnread'] is! bool) {
            thread['hasUnread'] = null;
          }
          list.add(thread);
        }
        if (page['hasMore'] != true) break;
        after = page['cursor'] as String;
      }
      if (!valid()) return;
      if (!await _store(
        currentScope,
        () => db.setMetadata('threads:$currentScope', {
          'values': list,
          'summaryAt': summaryAt,
          'historyGeneration': _historyMinimum,
        }),
      )) {
        return;
      }
      if (!valid()) return;
      threads = list;
      final historyTargets = _chatVisible || loadHistoryWhenHidden
          ? targets
          : const <String>[];
      for (final target in historyTargets) {
        if (!_chatVisible && !loadHistoryWhenHidden) break;
        if (target == focusedTarget) continue;
        if (!await refreshHistory(target)) return;
      }
      if (!valid()) return;
      await flushOutbound();
      if (!await _refreshStates(currentScope, valid)) return;
      if (!valid()) return;
      await _cancelClearedNotices(currentScope);
      if (!valid()) return;
      await _flush(currentScope, valid);
      if (valid()) {
        _unread = await db.unread(currentScope, uid);
        await _reloadPending(currentScope);
        // An optional shortcut service failure must not block messages or ACKs.
        try {
          if (_chatVisible ||
              loadHistoryWhenHidden ||
              _shortcuts == null ||
              _shortcutEdit != null) {
            await _syncShortcuts(currentScope);
          }
        } on CallableFailure catch (failure) {
          if (valid() && ['invalid-argument'].contains(failure.rejectionCode)) {
            final edit = await db.metadata('shortcutEdit:$currentScope');
            if (edit != null) {
              await _shortcutProgress(currentScope, edit, conflict: true);
            }
          }
        } catch (_) {
          // Keep the last confirmed library available offline.
        }
      }
    } catch (failure) {
      if (!active) return;
      if (!configApplied && !purgedBeforeNetwork) {
        try {
          await _localPurge();
        } catch (_) {
          // Preserve the original synchronization failure.
        }
      }
      if (!active) return;
      error = failure is CallableFailure
          ? failure.rejectionCode ?? failure.code
          : 'unavailable';
      if (error == 'permission-denied' &&
          !configVerified &&
          failure is CallableFailure &&
          failure.rejectionCode == 'permission-denied') {
        await _disableBackground();
        _generation++;
        final deniedScope = scope;
        config = null;
        scope = null;
        _history.clear();
        _directPending.clear();
        _historySyncedTargets.clear();
        _pending.clear();
        _hasQueuedSends = false;
        _receiptsPending = false;
        _clearDraftState();
        _notify();
        await _draftOperations.catchError((Object _) {});
        if (deniedScope != null) await db.clearScope(deniedScope);
        await db.customStatement('DELETE FROM chat_metadata WHERE key=?', [
          'account:$uid',
        ]);
      } else if (error == 'unauthenticated' ||
          error == 'failed-precondition' ||
          error == 'permission-denied') {
        await _disableBackground();
        _suspended = true;
        _history.clear();
        _directPending.clear();
        _historySyncedTargets.clear();
        _pending.clear();
      }
    } finally {
      busy = false;
      _scheduleQueuedRetry();
      _notify();
    }
  }

  int get _accountOffGeneration =>
      config?['account']?['offGeneration'] as int? ?? 0;
  int get _familyOffGeneration =>
      config?['policy']?['offGeneration'] as int? ?? 0;

  bool _isUnsigned(QueryRow row) => const {
    familyChatAwaitingTicket,
    'needs-ticket',
  }.contains(row.readNullable<String>('error'));

  Future<void> _flush(String currentScope, bool Function() valid) async {
    for (final operation in await db.outbox(currentScope)) {
      if (!valid() || !await _mayWrite()) return;
      final now = serverNow;
      final retention = operation.readNullable<int>('retention_until');
      final payload = Map<String, dynamic>.from(
        jsonDecode(operation.read<String>('payload')) as Map,
      );
      final error = operation.readNullable<String>('error');
      if (operation.read<int>('expires_at') <= now ||
          retention != null && retention <= now) {
        continue;
      }
      final id = operation.read<String>('id');
      final reader = chatReader;
      final current = config;
      if (reader != null &&
          current != null &&
          const {'text', 'question', 'answer'}.contains(payload['kind'])) {
        if (error == null || error == familyChatAwaitingTicket) {
          final target = operation.read<String>('target');
          final key = (currentScope, id);
          if (_migratingSends.add(key)) {
            unawaited(
              _migrateQueuedMessage(
                    reader: reader,
                    config: current,
                    currentScope: currentScope,
                    id: id,
                    target: target,
                    payload: payload,
                    valid: valid,
                  )
                  .whenComplete(() => _migratingSends.remove(key))
                  .catchError(
                    (Object error) => Log.w(
                      'FamilyChat',
                      'Queued SDK send failed (${error.runtimeType})',
                    ),
                  ),
            );
          }
        }
        continue;
      }
    }
    await _flushReceipts(currentScope, valid);
  }

  Future<void> _migrateQueuedMessage({
    required FirestoreFamilyChatReads reader,
    required Map<String, dynamic> config,
    required String currentScope,
    required String id,
    required String target,
    required Map<String, dynamic> payload,
    required bool Function() valid,
  }) async {
    final family = config['familyId'] as String;
    final accountOff = _accountOffGeneration;
    final familyOff = _familyOffGeneration;
    final stamp = _guardStamp;
    bool current() => valid() && _guardStamp == stamp;
    Future<bool> allowed() async =>
        current() && await _mayWrite() && await _remoteAdmission() && current();
    final signed = payload['ticket'] is String;
    final remoteId = _sdkMessageId(currentScope, id);
    final conversation = FirestoreFamilyChatReads.conversations(
      uid,
      config,
    )[target];
    if (conversation == null) return;
    Future<Map<String, dynamic>?> existing() async {
      final result = await reader.fetchMessageStates(
        uid: uid,
        familyId: family,
        ids: [remoteId],
        policy: config['policy'] as Map,
        conversationId: conversation,
        config: config,
        allowRequest: allowed,
      );
      return (result['messages'] as List)
          .cast<Map<String, dynamic>>()
          .where(
            (row) =>
                row['senderUid'] == uid &&
                row['kind'] == payload['kind'] &&
                row['text'] == (payload['text'] as String).trim() &&
                row['replyTo'] == payload['replyTo'] &&
                _canonical(row['answers']) ==
                    _canonical(payload['answers'] ?? const []),
          )
          .firstOrNull;
    }

    var confirmed = await existing();
    if (confirmed == null && await allowed()) {
      final admission = payload['_admission'] as Map?;
      Map? ticket;
      if (signed) {
        try {
          final encoded = (payload['ticket'] as String).split('.').first;
          ticket =
              jsonDecode(
                    utf8.decode(base64Url.decode(base64Url.normalize(encoded))),
                  )
                  as Map;
        } on FormatException {
          ticket = null;
        } on TypeError {
          ticket = null;
        }
      }
      final sameTicket =
          ticket?['uid'] == uid &&
          ticket?['fid'] == family &&
          ticket?['epoch'] == config['epoch'] &&
          ticket?['version'] == config['account']['revision'] &&
          ticket?['policyVersion'] == config['policy']['revision'];
      final sameComposer =
          admission?['accountOffGeneration'] == accountOff &&
          admission?['familyOffGeneration'] == familyOff;
      final sameAdmission = signed ? sameTicket : sameComposer;
      if (!sameAdmission) {
        await _serial(() async {
          if (current()) {
            await _store(
              currentScope,
              () => db.failOperation(currentScope, id, 'send-outcome-unknown'),
            );
          }
        });
        return;
      }
      try {
        await FirestoreFamilyChatWriter(reader.firestore).send(
          uid: uid,
          familyId: family,
          messageId: remoteId,
          targetUid: target,
          childUid: FirestoreFamilyChatWriter.childUid(config),
          senderDisplayName: FirestoreFamilyChatWriter.displayName(uid, config),
          eligibleParticipants: FirestoreFamilyChatWriter.eligibleParticipants(
            config,
          ),
          accountOffGeneration: accountOff,
          familyOffGeneration: familyOff,
          text: payload['text'] as String,
          kind: payload['kind'] as String,
          answers: (payload['answers'] as List? ?? const []).cast<String>(),
          replyTo: payload['replyTo'] as String?,
          answerIndex: payload['answerIndex'] as int?,
        );
      } on FirebaseException catch (error) {
        if (!const {
          'already-exists',
          'permission-denied',
        }.contains(error.code)) {
          rethrow;
        }
      }
      confirmed = await existing();
    }
    await _serial(() async {
      if (!current()) return;
      await _store(currentScope, () async {
        if (confirmed == null) {
          await db.failOperation(currentScope, id, 'send-outcome-unknown');
          return;
        }
        await db.saveMessage(
          currentScope,
          target,
          confirmed,
          serverNow: serverNow,
        );
        await db.complete(currentScope, id);
      });
      if (!current()) return;
      _history[target] = await _readHistory(currentScope, target);
      await _reloadPending(currentScope);
      _notify();
    });
  }

  /// Receipt changes do not advance message cursors, so they are refreshed
  /// by bounded Firestore reads across conversation targets.
  ///
  /// Necessary IDs (signed outbox operations whose outcome may be unknown and
  /// messages behind a live notification) go first but are capped while other
  /// threads have recent messages, so old threads keep progressing. The
  /// remaining slots rotate round-robin across targets and, within a target,
  /// across its newest 50 messages.
  Future<bool> _refreshStates(
    String currentScope,
    bool Function() valid,
  ) async {
    // An ID can be listed by several targets' histories (or a notice/outbox
    // row); the save below picks one canonical target.
    final targetsOf = <String, List<String>>{};
    void link(String id, String target) {
      final list = targetsOf.putIfAbsent(id, () => []);
      if (!list.contains(target)) list.add(target);
    }

    final necessary = <String>{};
    final outboxTarget = <String, String>{};
    final localOutboxId = <String, String>{};
    for (final operation in await db.outbox(currentScope)) {
      if (_isUnsigned(operation)) continue;
      final id = operation.read<String>('id');
      final remoteId = _sdkMessageId(currentScope, id);
      outboxTarget[remoteId] = operation.read<String>('target');
      localOutboxId[remoteId] = id;
      necessary.add(remoteId);
    }
    final recent = <String, List<String>>{};
    for (final target in targets) {
      for (final entry in outboxTarget.entries) {
        if (entry.value == target) link(entry.key, target);
      }
      for (final id in await db.notificationMessageIds(currentScope, target)) {
        link(id, target);
        necessary.add(id);
      }
      if (!valid()) return false;
      final ids = [
        for (final message in (_history[target] ?? const []).reversed.take(
          _statesBatch,
        ))
          message['id'] as String,
      ];
      for (final id in ids) {
        link(id, target);
      }
      recent[target] = [
        for (final id in ids)
          if (!necessary.contains(id)) id,
      ];
    }
    final batch = <String>[];
    final order = [
      for (final entry in recent.entries)
        if (entry.value.isNotEmpty) entry.key,
    ];
    final urgent = necessary.toList();
    if (urgent.isNotEmpty) {
      final cap = order.isEmpty ? _statesBatch : _statesNecessaryCap;
      final start = _statesNecessaryOffset % urgent.length;
      final take = math.min(cap, urgent.length);
      for (var i = 0; i < take; i++) {
        batch.add(urgent[(start + i) % urgent.length]);
      }
      _statesNecessaryOffset = urgent.length > take ? start + take : 0;
    }
    if (order.isNotEmpty) {
      final first = _statesTargetOffset % order.length;
      _statesTargetOffset = first + 1;
      final taken = <String, int>{};
      var progressed = true;
      while (batch.length < _statesBatch && progressed) {
        progressed = false;
        for (var i = 0; i < order.length && batch.length < _statesBatch; i++) {
          final target = order[(first + i) % order.length];
          final ids = recent[target]!;
          final count = taken[target] ?? 0;
          if (count >= ids.length) continue;
          final cursor = _statesCursor[target] ?? 0;
          final id = ids[(cursor + count) % ids.length];
          if (!batch.contains(id)) batch.add(id);
          taken[target] = count + 1;
          progressed = true;
        }
      }
      for (final entry in taken.entries) {
        _statesCursor[entry.key] =
            ((_statesCursor[entry.key] ?? 0) + entry.value) %
            recent[entry.key]!.length;
      }
    }
    if (batch.isEmpty || !valid()) return valid();
    final pages = await Future.wait([
      for (final target in targets)
        if (batch.any((id) => targetsOf[id]?.contains(target) == true))
          _fetchMessageStates(target, [
            for (final id in batch)
              if (targetsOf[id]?.contains(target) == true) id,
          ]),
    ]);
    if (!valid()) return false;
    final touched = <String>{};
    if (!await _store(currentScope, () async {
      for (final value in pages.expand((page) => page['messages'] as List)) {
        final message = Map<String, dynamic>.from(value as Map);
        final owners = targetsOf[message['id']] ?? const <String>[];
        if (owners.isEmpty ||
            !await db.historyAllows(
              currentScope,
              message['historyGeneration'] as int? ?? 0,
            )) {
          continue;
        }
        // Messages are keyed by scope+id, so exactly one target may own it:
        // the canonical family conversation wins over discovery order.
        final target = message['conversationId'] == 'family'
            ? 'family'
            : owners.firstWhere(
                (owner) => owner != 'family',
                orElse: () => owners.first,
              );
        await db.saveMessage(
          currentScope,
          target,
          message,
          serverNow: serverNow,
        );
        touched.addAll(owners);
        touched.add(target);
        final remoteId = message['id'] as String;
        final queuedId = localOutboxId[remoteId];
        if (queuedId != null &&
            message['senderUid'] == uid &&
            outboxTarget[remoteId] == target) {
          await db.complete(currentScope, queuedId);
        } else {
          await db.complete(currentScope, remoteId);
        }
      }
    })) {
      return false;
    }
    for (final target in touched) {
      if (!valid()) return false;
      _history[target] = await _readHistory(currentScope, target);
    }
    return valid();
  }

  /// Timeouts and rate limiting surface as `unavailable` without a definitive
  /// server rejection; authorization, admission (`cancelled`) and other
  /// rejections are not transient.
  static bool _transient(Object failure) =>
      failure is TimeoutException ||
      failure is CallableFailure &&
          failure.code == 'unavailable' &&
          failure.rejectionCode == null;

  /// ACKs stay durable in `chat_actions`. A transient ACK failure leaves them
  /// queued for the bounded session retry and does not abort fetch or outbox.
  void _scheduleReceiptFlush(String currentScope) {
    final stamp = _guardStamp;
    final generation = _generation;
    final key = (currentScope, stamp, generation);
    if (!_receiptFlushQueued.add(key)) {
      _receiptFlushAgain.add(key);
      return;
    }
    bool valid() =>
        active &&
        serverVerified &&
        scope == currentScope &&
        _guardStamp == stamp &&
        _generation == generation;
    unawaited(
      _serial(() async {
        try {
          do {
            _receiptFlushAgain.remove(key);
            if (!valid()) return;
            try {
              await _flushReceipts(currentScope, valid);
            } catch (_) {
              // Local receipts remain durable if device/network admission fails.
              if (valid()) _receiptsPending = true;
            }
          } while (valid() && _receiptFlushAgain.contains(key));
        } finally {
          _receiptFlushQueued.remove(key);
          _receiptFlushAgain.remove(key);
          if (valid()) _scheduleQueuedRetry();
        }
      }).catchError((Object _) {}),
    );
  }

  Future<void> _flushReceipts(
    String currentScope,
    bool Function() valid,
  ) async {
    if (!valid()) return;
    final actions = await db.receipts(currentScope);
    for (var offset = 0; offset < actions.length; offset += 50) {
      if (!valid() || !await _mayWrite()) return;
      final batch = actions.skip(offset).take(50).toList();
      final Map<String, dynamic> result;
      try {
        final items = <Map<String, Object?>>[];
        for (final action in batch) {
          final id = action.read<String>('id');
          final message = await db.message(currentScope, id);
          items.add({
            'messageId': id,
            'read': action.read<int>('is_read') == 1,
            'conversationId': message?['conversationId'],
          });
        }
        result = await _acknowledge(items);
      } catch (failure) {
        if (!_transient(failure)) rethrow;
        if (valid()) _receiptsPending = true;
        return;
      }
      if (!valid()) return;
      final completed = <dynamic>{
        ...result['acknowledged'] as List,
        ...result['ignored'] as List,
      };
      if (!await _store(currentScope, () async {
        for (final action in batch) {
          final id = action.read<String>('id');
          if (completed.contains(id)) {
            await db.completeReceipt(
              currentScope,
              id,
              action.read<int>('is_read') == 1,
            );
          }
        }
      }))
        return;
    }
    // Every batch reached the server; unacknowledged leftovers are retried by
    // the next ordinary sync rather than by the retry lifecycle.
    if (valid()) _receiptsPending = false;
  }

  int get historyGeneration => _historyMinimum;

  Future<String> createTreatmentRequest(
    String target,
    TreatmentRequestDetails details,
  ) async {
    final reader = chatReader;
    final current = config;
    final familyId = current?['familyId'];
    final senderEpoch = current?['epoch'];
    final recipient = members
        .where((value) => value['uid'] == target)
        .firstOrNull;
    final targetEpoch = recipient?['epoch'];
    if (reader == null ||
        current == null ||
        !serverVerified ||
        !isCurrentAccount() ||
        !isCaregiver ||
        familyId is! String ||
        senderEpoch is! String ||
        targetEpoch is! String ||
        recipient?['role'] != 'child' ||
        recipient?['enabled'] == false) {
      throw StateError('Treatment request is unavailable');
    }
    if (!await _mayWrite() ||
        !await _remoteAdmission() ||
        !serverVerified ||
        !identical(config, current)) {
      throw StateError('Treatment request is unavailable');
    }
    final requestId = createUuid();
    await FirestoreFamilyRequestDatabase(reader.firestore).create(
      address: (familyId: familyId, requestId: requestId),
      sender: (uid: uid, epoch: senderEpoch),
      recipient: (uid: target, epoch: targetEpoch),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        serverNow,
      ).add(const Duration(minutes: 30)),
      details: details,
      permitted: () async =>
          identical(config, current) &&
          await _localAdmission() &&
          identical(config, current),
      delivery: (
        accountOffGeneration: current['account']['offGeneration'] as int? ?? 0,
        familyOffGeneration: current['policy']['offGeneration'] as int? ?? 0,
      ),
    );
    if (active) {
      unawaited(synchronize(enqueueAgain: true).catchError((Object _) {}));
    }
    return 'request_$requestId';
  }

  Future<void> send(
    String target,
    String text, {
    List<String> answers = const [],
    String kind = 'text',
    String? replyTo,
    int? answerIndex,
    String? composerDraft,
  }) {
    final submittedScope = scope;
    final submittedHistory = _historyMinimum;
    final draftRevision = _draftRevisions[target];
    return _local(
      () => _send(
        target,
        text,
        submittedScope: submittedScope,
        submittedHistory: submittedHistory,
        draftRevision: draftRevision,
        answers: answers,
        kind: kind,
        replyTo: replyTo,
        answerIndex: answerIndex,
        composerDraft: composerDraft,
      ),
    );
  }

  Future<void> _send(
    String target,
    String text, {
    required String? submittedScope,
    required int submittedHistory,
    required int? draftRevision,
    required List<String> answers,
    required String kind,
    String? replyTo,
    int? answerIndex,
    String? composerDraft,
  }) async {
    if (!await _localAdmission() ||
        !canQueueComposer ||
        submittedScope == null ||
        submittedHistory != _historyMinimum ||
        scope != submittedScope) {
      throw StateError('Chat unavailable');
    }
    final currentScope = submittedScope;
    final stamp = serverVerified ? _guardStamp : null;
    final expectedVersion = stamp == null
        ? _cachedDraftVersion
        : (await db.fence.read())['version'] as String;
    if (expectedVersion == null) throw StateError('Chat unavailable');
    final generation = _generation;
    bool allowed() =>
        canQueueComposer &&
        scope == currentScope &&
        _generation == generation &&
        (stamp == null || serverVerified && _guardStamp == stamp);
    bool clearSubmittedDraft() =>
        composerDraft != null &&
        _drafts[target] == composerDraft &&
        _draftRevisions[target] == draftRevision;

    final reader = chatReader;
    final current = config;
    if (const {'text', 'question', 'answer'}.contains(kind) &&
        reader != null &&
        current != null) {
      final writer = FirestoreFamilyChatWriter(reader.firestore);
      final family = current['familyId'] as String;
      final id = writer.allocateId(family);
      final admitted = await db.withComposerQueueAdmission(
        uid: uid,
        scope: currentScope,
        expectedVersion: expectedVersion,
        expectedStamp: stamp,
        expectedHistoryGeneration: _historyMinimum,
        allowed: allowed,
        action: () async {
          if (clearSubmittedDraft()) {
            await db.saveDraft(currentScope, target, '', serverNow: serverNow);
          }
          return true;
        },
      );
      if (admitted != true || !allowed()) throw StateError('Chat unavailable');
      final queuedAt = serverNow;
      final pending = <String, dynamic>{
        'id': id,
        'scope': currentScope,
        'targetUid': target,
        'senderUid': uid,
        'sentAt': queuedAt,
        'expiresAt': familyChatMessageDeadline(
          current['policy'] as Map,
          queuedAt,
        ),
        'sequence': 0,
        'historyGeneration': _historyMinimum,
        'accountOffGeneration': _accountOffGeneration,
        'familyOffGeneration': _familyOffGeneration,
        'eligibleParticipants': FirestoreFamilyChatWriter.eligibleParticipants(
          current,
        ),
        'kind': kind,
        'text': text,
        'answers': answers,
        'replyTo': replyTo,
        'answerIndex': answerIndex,
        'receipts': <String, dynamic>{},
        'delivery': 'pending',
      };
      _directPending[id] = pending;
      _scheduleRetentionBoundary();
      if (clearSubmittedDraft()) {
        _drafts[target] = '';
        _draftEdits.remove(target);
        _draftRevisions[target] = (_draftRevisions[target] ?? 0) + 1;
      }
      _writeDirectMessage(
        writer,
        current,
        pending,
        expectedVersion: expectedVersion,
        expectedStamp: stamp,
      );
      if (showingOlder(target)) {
        unawaited(
          loadHistory(target, latest: true).catchError((Object error) {
            Log.w(
              'FamilyChat',
              'Could not reopen latest history (${error.runtimeType})',
            );
          }),
        );
      }
      return;
    }
    throw const CallableFailure('unavailable');
  }

  void _writeDirectMessage(
    FirestoreFamilyChatWriter writer,
    Map<String, dynamic> config,
    Map<String, dynamic> message, {
    required String expectedVersion,
    required String? expectedStamp,
  }) {
    final id = message['id'] as String;
    final currentScope = message['scope'] as String;
    final generation = _generation;
    message['delivery'] = 'pending';
    bool unchanged() =>
        canQueueComposer &&
        scope == currentScope &&
        _generation == generation &&
        (expectedStamp == null ||
            serverVerified && _guardStamp == expectedStamp) &&
        message['historyGeneration'] == _historyMinimum &&
        message['accountOffGeneration'] == _accountOffGeneration &&
        message['familyOffGeneration'] == _familyOffGeneration;
    final write = Future<void>.sync(() async {
      if (!unchanged() || !await _remoteAdmission()) {
        throw StateError('Family phone is not active');
      }
      // Admission was asynchronous. The independent durable fence may have
      // changed OFF→ON while the network check was in flight. Recheck the
      // exact original version/stamp/history before handing off to the SDK.
      final admitted = await db.withComposerQueueAdmission(
        uid: uid,
        scope: currentScope,
        expectedVersion: expectedVersion,
        expectedStamp: expectedStamp,
        expectedHistoryGeneration: message['historyGeneration'] as int,
        allowed: unchanged,
        action: () async => true,
      );
      if (admitted != true || !unchanged()) {
        throw StateError('Chat session changed');
      }
      await writer.send(
        uid: uid,
        familyId: config['familyId'] as String,
        messageId: id,
        targetUid: message['targetUid'] as String,
        childUid: FirestoreFamilyChatWriter.childUid(config),
        senderDisplayName: FirestoreFamilyChatWriter.displayName(uid, config),
        eligibleParticipants:
            message['eligibleParticipants'] as Map<String, String>,
        accountOffGeneration: message['accountOffGeneration'] as int,
        familyOffGeneration: message['familyOffGeneration'] as int,
        text: message['text'] as String,
        kind: message['kind'] as String,
        answers: (message['answers'] as List).cast<String>(),
        replyTo: message['replyTo'] as String?,
        answerIndex: message['answerIndex'] as int?,
      );
    });
    _notify();
    unawaited(
      write.catchError((Object _) {
        if (identical(_directPending[id], message) &&
            active &&
            scope == message['scope']) {
          message['delivery'] = 'failed';
          _notify();
        }
      }),
    );
  }

  Future<bool> markRead(String target, {Set<String>? ids}) =>
      _local(() => _markRead(target, ids));
  Future<bool> _markRead(String target, Set<String>? ids) async {
    if (historyClearPending || scope == null) return false;
    final currentScope = scope!;
    // The receipts and notification cancellation markers are local SQLite
    // writes. Admit once, then commit the whole batch under the durable
    // account/scope/history fence; remote receipt delivery still revalidates.
    final stamp = _guardStamp;
    final notices = await _write(currentScope, () async {
      final pending = <FamilyChatNotice>[];
      for (final message in messages(target)) {
        if (!active ||
            !serverVerified ||
            scope != currentScope ||
            stamp != _guardStamp) {
          throw StateError('Chat unavailable');
        }
        if ((ids == null || ids.contains(message['id'])) &&
            message['senderUid'] != uid &&
            (message['receipts'] as Map?)?[uid]?['readAt'] == null) {
          final answers = message['answers'];
          final keepNotification =
              ((message['kind'] == 'question' &&
                      answers is List &&
                      answers.isNotEmpty) ||
                  (message['kind'] == 'lowTreatment' &&
                      message['treatmentResult'] == null)) &&
              await db.hasPendingNotificationRetry(
                currentScope,
                message['id'] as String,
              );
          await db.queueReceipt(currentScope, message['id'] as String, true);
          if (!keepNotification) {
            await db.markMessageNotificationForCancellation(
              currentScope,
              message['id'] as String,
            );
            pending.add(
              familyChatNotice(currentScope, message['id'] as String),
            );
          }
        }
      }
      if (!active ||
          !serverVerified ||
          scope != currentScope ||
          stamp != _guardStamp) {
        throw StateError('Chat unavailable');
      }
      return pending;
    });
    if (notices == null || !active || scope != currentScope) return false;
    _history[target] = await _readHistory(currentScope, target);
    _unread = await db.unread(currentScope, uid);
    _notify();
    unawaited(
      FamilyChatNotificationPlatform.cancel(
        db,
        notices,
        keepTrying: () => active && enabled,
        operation: notificationPresenter?.cancel,
      ),
    );
    _scheduleReceiptFlush(currentScope);
    return true;
  }

  void _clearDraftState() {
    _drafts.clear();
    _draftEdits.clear();
    _expiredDrafts.clear();
    _draftRevisions.clear();
  }

  Future<void> saveDraft(String target, String text, {bool edited = true}) {
    if (!_mayPersistDraft) return Future.value();
    if (edited) {
      stageDraft(target, text);
    } else if ((_drafts[target] ?? '') != text) {
      return Future.value();
    }
    final revision = _draftRevisions[target];
    final currentScope = scope!;
    return _local(() async {
      if (_draftRevisions[target] != revision) return;
      await _saveDraft(target, text, currentScope);
    });
  }

  void stageDraft(String target, String text) {
    if (!_mayPersistDraft) return;
    if ((_drafts[target] ?? '') == text) return;
    _drafts[target] = text;
    _expiredDrafts.remove(target);
    final now = serverNow;
    final days = switch (config?['policy']?['retention']) {
      'day' => 1,
      'month' => 30,
      'unlimited' => null,
      _ => 7,
    };
    _draftEdits[target] = (
      at: now,
      policyRevision: config?['policy']?['revision'] as int? ?? 0,
      until: days == null ? null : now + days * 86400000,
    );
    _draftRevisions[target] = (_draftRevisions[target] ?? 0) + 1;
  }

  void suspendIdentity() {
    _serverVerified = false;
    unawaited(
      _disableBackground().then<void>((_) {}).catchError((Object _) {
        if (active) {
          error = 'unavailable';
          _notify();
        }
      }),
    );
    _suspended = true;
    _stopInboxWatch();
    _notify();
  }

  bool get _mayPersistDraft =>
      active &&
      !_suspended &&
      scope != null &&
      config?['account']?['enabled'] == true &&
      config?['policy']?['enabled'] == true;
  Future<void> _saveDraft(
    String target,
    String text,
    String currentScope,
  ) async {
    if (!_mayPersistDraft || scope != currentScope || !await _localAdmission())
      return;
    final edit = _draftEdits[target];
    final revision = _draftRevisions[target];
    var saved = false;
    if (serverVerified) {
      saved = await _store(
        currentScope,
        () => db.saveDraft(
          currentScope,
          target,
          text,
          serverNow: serverNow,
          edit: edit,
          allowCreate: edit != null,
        ),
      );
    } else if (_cachedDraftVersion != null) {
      saved = await db.saveCachedDraft(
        uid,
        currentScope,
        target,
        text,
        expectedVersion: _cachedDraftVersion!,
        expectedHistoryGeneration: _historyMinimum,
        allowed: () => _mayPersistDraft && scope == currentScope,
        serverNow: serverNow,
        edit: edit,
        allowCreate: edit != null,
      );
    }
    if (saved &&
        _mayPersistDraft &&
        scope == currentScope &&
        _draftRevisions[target] == revision) {
      _draftEdits.remove(target);
      final stored = await db.draft(currentScope, target);
      if (_mayPersistDraft &&
          scope == currentScope &&
          _draftRevisions[target] == revision &&
          stored != text) {
        _drafts[target] = stored;
        if (text.isNotEmpty && stored.isEmpty) _expiredDrafts.add(target);
        _notify();
      }
    }
  }

  Future<void> retry(String target, String id) => _serial(() async {
    await _synchronize();
    if (!await _mayWrite()) return;
    final currentScope = scope!;
    final direct = _directPending[id];
    if (direct != null) {
      final reader = chatReader;
      final current = config;
      if (reader != null &&
          current != null &&
          direct['scope'] == currentScope &&
          direct['targetUid'] == target &&
          direct['historyGeneration'] == _historyMinimum &&
          direct['accountOffGeneration'] == _accountOffGeneration &&
          direct['familyOffGeneration'] == _familyOffGeneration &&
          direct['delivery'] == 'failed') {
        final stamp = _guardStamp;
        final version = (await db.fence.read())['version'];
        if (version is! String ||
            !serverVerified ||
            scope != currentScope ||
            stamp != _guardStamp)
          return;
        _writeDirectMessage(
          FirestoreFamilyChatWriter(reader.firestore),
          current,
          direct,
          expectedVersion: version,
          expectedStamp: stamp,
        );
      }
      return;
    }
    final operation = (await db.outbox(
      currentScope,
    )).where((row) => row.read<String>('id') == id).firstOrNull;
    if (operation == null ||
        operation.readNullable<String>('error') == null ||
        operation.readNullable<String>('error') == familyChatAwaitingTicket) {
      return;
    }
    final originalPayload = Map<String, dynamic>.from(
      jsonDecode(operation.read<String>('payload')) as Map,
    );
    if (familyReplyOperationStatus(
          error: operation.readNullable<String>('error'),
          signed: originalPayload['ticket'] is String,
        ) ==
        FamilyQuestionReplyStatus.unknown) {
      throw StateError('Verify the original operation instead of resending');
    }
    final body = Map<String, dynamic>.from(originalPayload)
      ..remove('ticket')
      ..remove('targetUid');
    if (body['kind'] == 'lowTreatment') {
      throw StateError('Expired treatment requests need a new confirmation');
    }
    var destination = target;
    if (body['replyTo'] is String) {
      final result = await _fetchMessageStates(target, [
        body['replyTo'] as String,
      ]);
      if (!enabled || scope != currentScope) return;
      final parents = result['messages'] as List;
      final parent = parents.firstOrNull as Map?;
      if (parent == null ||
          parent['participants']?[uid] != config!['epoch'] ||
          parent['receipts']?[uid] == null ||
          parent['expiresAt'] != null &&
              (parent['expiresAt'] as int) <= serverNow) {
        await db.failOperation(currentScope, id, 'expired');
        await _reloadPending(currentScope);
        _notify();
        throw StateError('This question is no longer available');
      }
      final peers = (parent['participants'] as Map).keys
          .where((key) => key != uid)
          .toList();
      if (parent['conversationId'] != 'family' && peers.length != 1) {
        throw StateError('Conversation unavailable');
      }
      destination = parent['conversationId'] == 'family'
          ? 'family'
          : peers.single as String;
    }
    if (operation.readNullable<String>('error') == 'needs-ticket') {
      await _store(
        currentScope,
        () => db.promoteNotificationDraft(
          currentScope,
          id,
          serverNow,
          target: destination,
        ),
      );
    } else {
      await _store(currentScope, () async {
        await db.complete(currentScope, id);
        final next = await db.enqueue(
          currentScope,
          destination,
          body,
          serverNow,
          originalLifetime: (
            at: operation.read<int>('created_at'),
            policyRevision: operation.read<int>('policy_revision'),
            until: operation.readNullable<int>('retention_until'),
          ),
        );
        if (next == null) throw StateError('Reconnect before retrying');
      });
    }
    await _reloadPending(currentScope);
    await _synchronize();
  });

  Future<void> verifyOutcome(String target, String id) => _serial(() async {
    await _synchronize();
    if (!await _mayWrite()) return;
    final currentScope = scope!;
    final operation = (await db.outbox(
      currentScope,
    )).where((row) => row.read<String>('id') == id).firstOrNull;
    if (operation != null &&
        (operation.read<String>('target') != target ||
            !const {
              'send-outcome-unknown',
              'expired',
            }.contains(operation.readNullable<String>('error')))) {
      return;
    }
    if (operation == null) {
      final marker = await db.metadata('outcome:$currentScope:$id');
      if (marker?['target'] != target) return;
    }
    final remoteId = _sdkMessageId(currentScope, id);
    final result = await _fetchMessageStates(target, [remoteId]);
    final message = (result['messages'] as List)
        .cast<Map>()
        .where((value) => value['id'] == remoteId && value['senderUid'] == uid)
        .firstOrNull;
    if (message != null &&
        !await _store(currentScope, () async {
          await db.saveMessage(
            currentScope,
            target,
            Map<String, dynamic>.from(message),
            serverNow: serverNow,
          );
          await db.complete(currentScope, id);
        })) {
      return;
    }
    _history[target] = await _readHistory(currentScope, target);
    if (!enabled || scope != currentScope) return;
    await _reloadPending(currentScope);
    _notify();
  });

  String _sdkMessageId(String scope, String outboxId) => outboxId.length >= 20
      ? outboxId
      : sha256.convert(utf8.encode('$scope:$outboxId')).toString();

  Future<void> _reloadPending(String currentScope) async {
    final operations = await db.outbox(currentScope);
    final outcomes = await db.outcomeMarkers(currentScope);
    if (!active || scope != currentScope) return;
    final now = serverNow;
    _hasQueuedSends = operations.any((row) {
      final error = row.readNullable<String>('error');
      final retention = row.readNullable<int>('retention_until');
      return (error == null || error == familyChatAwaitingTicket) &&
          row.read<int>('expires_at') > now &&
          (retention == null || retention > now);
    });
    _scheduleQueuedRetry();
    _pending.clear();
    for (final row in operations) {
      final payload = Map<String, dynamic>.from(
        jsonDecode(row.read<String>('payload')) as Map,
      )..remove('_admission');
      final target = row.read<String>('target');
      final error = row.readNullable<String>('error');
      (_pending[target] ??= []).add({
        ...payload,
        'id': row.read<String>('id'),
        'senderUid': uid,
        'sentAt': row.read<int>('created_at'),
        'sequence': 0,
        'operationError': error,
        'operationSigned': payload['ticket'] is String,
        'delivery': error == null || error == familyChatAwaitingTicket
            ? 'pending'
            : 'failed',
        'sendOutcomeUnknown':
            familyReplyOperationStatus(
              error: error,
              signed: payload['ticket'] is String,
            ) ==
            FamilyQuestionReplyStatus.unknown,
        'receipts': <String, dynamic>{},
      });
    }
    final known = <Object?>{
      for (final messages in _history.values)
        ...messages.map((row) => row['id']),
      ...operations.map((row) => row.read<String>('id')),
    };
    for (final marker in outcomes) {
      if (known.contains(marker['id'])) continue;
      final target = marker['target'] as String;
      (_pending[target] ??= []).add({
        'id': marker['id'],
        'text': 'Treść wiadomości została usunięta z tego urządzenia.',
        'kind': 'text',
        'senderUid': uid,
        'sentAt': marker['createdAt'],
        'sequence': 0,
        'delivery': 'failed',
        'sendOutcomeUnknown': true,
        'redactedOutcome': true,
        'outcomeKind': marker['kind'],
        if (marker['replyTo'] is String) 'replyTo': marker['replyTo'],
        'receipts': <String, dynamic>{},
      });
    }
  }

  Future<void> discardOutcome(String target, String id) => _local(() async {
    if (!await _mayWrite()) return;
    final currentScope = scope!;
    final marker = await db.metadata('outcome:$currentScope:$id');
    if (marker?['target'] != target) return;
    await _store(currentScope, () => db.clearOutcome(currentScope, id));
    await _reloadPending(currentScope);
    _notify();
  });

  /// Idempotent: later calls return the first call's pending cleanup, so
  /// callers (and tests before closing the database) can drain it.
  Future<void> invalidate({bool preserveHistory = false}) {
    final pending = _invalidation;
    if (pending != null) return pending;
    final background = _disableBackground();
    final oldScope = scope;
    _invalidated = true;
    _generation++;
    _stopInboxWatch();
    config = null;
    scope = null;
    _history.clear();
    _directPending.clear();
    _historySyncedTargets.clear();
    _pending.clear();
    _hasQueuedSends = false;
    _receiptsPending = false;
    _clearDraftState();
    threads = [];
    // Assigned before notifying so a re-entrant listener gets this cleanup.
    final cleanup = _invalidation = _serial(() async {
      await background;
      await _clear(oldScope, preserveHistory: preserveHistory);
    });
    _notify();
    return cleanup;
  }

  Future<void> _clear(String? oldScope, {required bool preserveHistory}) async {
    _generation++;
    _stopInboxWatch();
    config = null;
    _history.clear();
    _historySyncedTargets.clear();
    _pending.clear();
    _hasQueuedSends = false;
    _receiptsPending = false;
    _clearDraftState();
    scope = null;
    await _draftOperations.catchError((Object _) {});
    if (oldScope != null) {
      await db.clearScope(oldScope, preserveHistory: preserveHistory);
    }
    await db.clearAccount(uid, preserveHistory: preserveHistory);
    _notify();
  }

  @override
  void dispose() {
    unawaited(_notificationUnreadChanges?.cancel());
    _disposed = true;
    _generation++;
    _stopInboxWatch();
    _cancelQueuedRetry(reset: true);
    super.dispose();
  }
}
