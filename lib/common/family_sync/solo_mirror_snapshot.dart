import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'family_mirror_integration.dart';

/// An explicit, immutable backup generation. No publication lease, executor,
/// workflow lock, command queue or account credentials are part of this format.
class SoloMirrorRecord {
  SoloMirrorRecord({
    required this.kind,
    required this.id,
    required Map<String, Object?> payload,
  }) : payload = Map.unmodifiable(payload) {
    final integration = soloMirrorIntegrations.where(
      (item) => item.kind == kind,
    );
    if (integration.length != 1) {
      throw const FormatException('Unknown solo backup record kind');
    }
    final contract = integration.single;
    final allowed = {
      ...contract.columns,
      if (kind == 'meals') ...['add_on_progress', 'treatment_surplus'],
    };
    if (payload.keys.any((key) => !allowed.contains(key)) ||
        contract.keys.any((key) => payload[key] is! int) ||
        contract.keys.map((key) => payload[key]).join('_') != id ||
        id.length > 42 ||
        !RegExp(r'^[1-9][0-9]*(?:_[1-9][0-9]*)*$').hasMatch(id)) {
      throw const FormatException('Invalid solo backup record');
    }
    for (final value in payload.values) {
      if (value != null &&
          value is! String &&
          value is! bool &&
          !(value is num &&
              value.isFinite &&
              value.abs() <= 9007199254740991)) {
        throw const FormatException('Unsupported solo backup field');
      }
    }
  }

  final String kind;
  final String id;
  final Map<String, Object?> payload;

  String get documentId => '${kind}_$id';

  Map<String, Object?> toMap() => {'kind': kind, 'id': id, 'payload': payload};

  factory SoloMirrorRecord.fromMap(
    String documentId,
    Map<String, Object?> map,
  ) {
    if (map.length != 3 ||
        map['kind'] is! String ||
        map['id'] is! String ||
        map['payload'] is! Map) {
      throw const FormatException('Invalid solo backup record envelope');
    }
    final record = SoloMirrorRecord(
      kind: map['kind'] as String,
      id: map['id'] as String,
      payload: Map<String, Object?>.from(map['payload'] as Map),
    );
    if (record.documentId != documentId) {
      throw const FormatException('Solo backup record ID mismatch');
    }
    return record;
  }
}

Iterable<FamilyMirrorIntegration> get soloMirrorIntegrations =>
    familyMirrorIntegrations.where((item) => item.kind != 'workflowLocks');

class SoloMirrorHead {
  SoloMirrorHead({
    required this.generationId,
    required this.recordCount,
    required this.digest,
  }) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(generationId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
        recordCount < 0 ||
        recordCount > maxRecords) {
      throw const FormatException('Invalid solo backup head');
    }
  }

  static const formatVersion = 1;
  static const maxRecords = 100000;

  final String generationId;
  final int recordCount;
  final String digest;

  Map<String, Object?> toMap() => {
    'formatVersion': formatVersion,
    'generationId': generationId,
    'recordCount': recordCount,
    'digest': digest,
  };

  factory SoloMirrorHead.fromMap(Map<String, Object?> map) {
    if (map.length != 4 ||
        map['formatVersion'] != formatVersion ||
        map['generationId'] is! String ||
        map['recordCount'] is! int ||
        map['digest'] is! String) {
      throw const FormatException('Unsupported solo backup format');
    }
    return SoloMirrorHead(
      generationId: map['generationId'] as String,
      recordCount: map['recordCount'] as int,
      digest: map['digest'] as String,
    );
  }

  bool matches(SoloMirrorHead? other) =>
      generationId == other?.generationId &&
      recordCount == other?.recordCount &&
      digest == other?.digest;

  factory SoloMirrorHead.capture(
    String generationId,
    List<SoloMirrorRecord> records,
  ) => SoloMirrorHead(
    generationId: generationId,
    recordCount: records.length,
    digest: _digest(generationId, records),
  );

  void verify(List<SoloMirrorRecord> records) {
    if (records.length != recordCount ||
        _digest(generationId, records) != digest) {
      throw const FormatException('Incomplete or changed solo backup');
    }
  }

  static String _digest(String generationId, List<SoloMirrorRecord> records) {
    final sorted = records.toList()
      ..sort((a, b) => a.documentId.compareTo(b.documentId));
    if (sorted.map((record) => record.documentId).toSet().length !=
        sorted.length) {
      throw const FormatException('Duplicate solo backup records');
    }
    final canonical = [
      formatVersion,
      generationId,
      for (final record in sorted)
        [
          record.kind,
          record.id,
          for (final key in (record.payload.keys.toList()..sort()))
            // Firestore may transport an integral double as an integer.
            [
              key,
              record.payload[key] is num
                  ? [
                      'number',
                      (record.payload[key] as num).toDouble().toString(),
                    ]
                  : record.payload[key],
            ],
        ],
    ];
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }
}

/// An immutable upload plan whose manifest is computed from exactly the
/// records that will be sent. The store cannot receive a mismatched head
/// or a mutable list; no second full digest is needed before upload.
final class CapturedSoloMirrorSnapshot {
  CapturedSoloMirrorSnapshot._(this.head, this.records);

  factory CapturedSoloMirrorSnapshot.capture(
    String generationId,
    List<SoloMirrorRecord> records,
  ) {
    final frozen = List<SoloMirrorRecord>.unmodifiable(records);
    return CapturedSoloMirrorSnapshot._(
      SoloMirrorHead.capture(generationId, frozen),
      frozen,
    );
  }

  final SoloMirrorHead head;
  final List<SoloMirrorRecord> records;
}

String newSoloMirrorGenerationId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Deletion/retention can be incomplete if connectivity or account scope
/// changes, or another device has a recent unfinished backup.
class SoloMirrorCleanupResult {
  const SoloMirrorCleanupResult({
    this.recentStagingCount = 0,
    this.failedGenerationCount = 0,
    this.scanFailed = false,
    this.activeHeadAfterDelete = false,
  });

  final int recentStagingCount;
  final int failedGenerationCount;
  final bool scanFailed;
  final bool activeHeadAfterDelete;
  bool get complete =>
      recentStagingCount == 0 &&
      failedGenerationCount == 0 &&
      !scanFailed &&
      !activeHeadAfterDelete;
}

class SoloMirrorBackupResult {
  const SoloMirrorBackupResult(this.head, this.cleanup);
  final SoloMirrorHead head;
  final SoloMirrorCleanupResult cleanup;
}

abstract interface class SoloMirrorStore {
  Future<bool> hasNoMembership(String uid);
  Future<SoloMirrorHead?> readHead(String uid);
  Future<void> publish({
    required String uid,
    required SoloMirrorHead? expected,
    required CapturedSoloMirrorSnapshot snapshot,
    required Future<bool> Function() permitted,
  });
  Future<SoloMirrorCleanupResult> cleanupInactive({
    required String uid,
    String? activeGenerationId,
    required Future<bool> Function() permitted,
  });
  Future<SoloMirrorCleanupResult> deleteSnapshot({
    required String uid,
    required SoloMirrorHead? expected,
    required Future<bool> Function() permitted,
  });

  /// Returns server records; the caller checks the confirmed head digest once
  /// before admitting them to the local importer.
  Future<List<SoloMirrorRecord>> download({
    required String uid,
    required SoloMirrorHead head,
    required Future<bool> Function() permitted,
  });
}
