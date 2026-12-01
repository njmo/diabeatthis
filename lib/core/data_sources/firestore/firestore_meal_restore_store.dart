import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

import '../../../common/family_sync/family_restore_manifest.dart';
import '../../../common/family_sync/validate_family_meal_restore.dart';
import '../../drift/family_sync/export_family_meal_restore.dart';

/// Publishes a private meal restore generation. Each generation is immutable.
/// Readers must wait for the manifest and validate the downloaded records.
class FirestoreMealRestoreStore {
  const FirestoreMealRestoreStore(this._firestore);

  final FirebaseFirestore _firestore;
  static const _maxRows = 25000;
  static const _maxBytes = 64 * 1024 * 1024;

  /// Reads only server-confirmed rows and returns a validated meal slice.
  Future<
    ({
      FamilyRestoreManifest manifest,
      RestoreRows rows,
      int omittedLocalWizardLinks,
    })
  >
  download({
    required String familyId,
    required String childUid,
    required String sourceId,
    required String generationId,
    required Future<bool> Function() isCurrentScope,
  }) async {
    if (!await isCurrentScope()) throw StateError('Restore scope changed');
    final generation = _generation(familyId, childUid, generationId);
    const server = GetOptions(source: Source.server);
    final header = await generation.get(server);
    final data = header.data();
    if (data == null ||
        header.metadata.hasPendingWrites ||
        header.metadata.isFromCache ||
        data['sourceId'] != sourceId ||
        data['generationId'] != generationId ||
        data['formatVersion'] is! int ||
        data['schemaVersion'] is! int ||
        data['digest'] is! String ||
        (data.containsKey('digestScopedRows') &&
            data['digestScopedRows'] != true) ||
        data['omittedLocalWizardLinks'] is! int ||
        (data['omittedLocalWizardLinks'] as int) < 0) {
      throw const FormatException('Invalid restore manifest');
    }
    final counts = data['rowCounts'];
    if (counts is! Map ||
        counts.entries.any(
          (entry) =>
              entry.key is! String || entry.value is! int || entry.value < 0,
        )) {
      throw const FormatException('Invalid restore row counts');
    }
    final manifest = FamilyRestoreManifest(
      formatVersion: data['formatVersion'] as int,
      schemaVersion: data['schemaVersion'] as int,
      sourceId: sourceId,
      generationId: generationId,
      rowCounts: Map<String, int>.from(counts),
      digest: data['digest'] as String,
    );
    if (manifest.formatVersion != FamilyRestoreManifest.currentFormatVersion ||
        manifest.rowCounts.length != familyMealRestoreColumns.length ||
        !familyMealRestoreColumns.keys.every(manifest.rowCounts.containsKey) ||
        manifest.rowCounts.values.any((rowCount) => rowCount > _maxRows) ||
        manifest.rowCounts.values.fold(
              0,
              (total, rowCount) => total + rowCount,
            ) >
            _maxRows) {
      throw const FormatException('Unsupported restore manifest');
    }
    final rows = <String, List<Map<String, Object?>>>{
      for (final table in manifest.rowCounts.keys) table: [],
    };
    final prefix = data['digestScopedRows'] == true ? '${manifest.digest}_' : '';
    var query = generation
        .collection('rows')
        .orderBy(FieldPath.documentId)
        .limit(200);
    if (prefix.isNotEmpty) {
      query = query.startAt([prefix]).endBefore(['${manifest.digest}`']);
    }
    QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
    var receivedBytes = 0;
    while (true) {
      if (!await isCurrentScope()) throw StateError('Restore scope changed');
      final records =
          await (cursor == null ? query : query.startAfterDocument(cursor)).get(
            server,
          );
      if (records.metadata.hasPendingWrites || records.metadata.isFromCache) {
        throw const FormatException('Restore contains unconfirmed records');
      }
      for (final document in records.docs) {
        final record = document.data();
        receivedBytes += utf8.encode(jsonEncode(record)).length;
        if (receivedBytes > _maxBytes) {
          throw const FormatException('Restore exceeds size limit');
        }
        final table = record['table'];
        final row = record['row'];
        if (record['sourceId'] != sourceId ||
            table is! String ||
            !rows.containsKey(table) ||
            row is! Map<String, dynamic>) {
          throw const FormatException('Invalid restore record');
        }
        final immutable = Map<String, Object?>.unmodifiable(row);
        if (document.id != '$prefix${table}_${_rowDigest(immutable)}') {
          throw const FormatException('Invalid restore record identity');
        }
        final tableRows = rows[table]!;
        if (tableRows.length >= manifest.rowCounts[table]!) {
          throw const FormatException('Restore contains unexpected records');
        }
        tableRows.add(immutable);
      }
      if (records.size < 200) break;
      cursor = records.docs.last;
    }
    await validateFamilyMealRestore(
      manifest: manifest,
      rows: rows,
      expectedSourceId: sourceId,
      expectedGenerationId: generationId,
    );
    if (!await isCurrentScope()) throw StateError('Restore scope changed');
    return (
      manifest: manifest,
      rows: Map<String, List<Map<String, Object?>>>.unmodifiable(
        rows.map(
          (table, records) => MapEntry(table, List.unmodifiable(records)),
        ),
      ),
      omittedLocalWizardLinks: data['omittedLocalWizardLinks'] as int,
    );
  }

  Future<void> publish({
    required String familyId,
    required String childUid,
    required String sourceId,
    required FamilyRestoreManifest manifest,
    required RestoreRows rows,
    required int omittedLocalWizardLinks,
    required Future<bool> Function() isCurrentScope,
  }) async {
    if (!await isCurrentScope()) throw StateError('Restore scope changed');
    final generationId = manifest.generationId;
    final generation = _generation(familyId, childUid, generationId);
    if (omittedLocalWizardLinks < 0) {
      throw const FormatException('Invalid restore omission count');
    }
    final snapshot = {
      for (final table in rows.entries)
        table.key: [
          for (final row in table.value) Map<String, Object?>.of(row),
        ],
    };
    await validateFamilyMealRestore(
      manifest: manifest,
      rows: snapshot,
      expectedSourceId: sourceId,
      expectedGenerationId: generationId,
    );

    final documents = [
      for (final table in snapshot.entries)
        for (final row in table.value)
          (
            id: '${manifest.digest}_${table.key}_${_rowDigest(row)}',
            data: <String, Object?>{
              'sourceId': sourceId,
              'table': table.key,
              'row': row,
            },
          ),
    ];
    if (documents.length > _maxRows) {
      throw const FormatException('Restore exceeds row limit');
    }
    const batchByteLimit = 512 * 1024;
    var batch = _firestore.batch();
    var bytes = 0;
    var count = 0;
    var totalBytes = 0;
    for (final document in documents) {
      final size = utf8.encode(jsonEncode(document.data)).length;
      totalBytes += size;
      if (size > batchByteLimit || totalBytes > _maxBytes) {
        throw const FormatException('Restore exceeds size limit');
      }
      if (count == 100 || bytes + size > batchByteLimit) {
        if (!await isCurrentScope()) throw StateError('Restore scope changed');
        await batch.commit();
        batch = _firestore.batch();
        bytes = 0;
        count = 0;
      }
      batch.set(generation.collection('rows').doc(document.id), document.data);
      bytes += size;
      count++;
    }
    if (count > 0) {
      if (!await isCurrentScope()) throw StateError('Restore scope changed');
      await batch.commit();
    }

    // Do not expose the generation as complete until every batch is committed.
    if (!await isCurrentScope()) throw StateError('Restore scope changed');
    await generation.set({
      'formatVersion': manifest.formatVersion,
      'schemaVersion': manifest.schemaVersion,
      'sourceId': sourceId,
      'generationId': generationId,
      'rowCounts': manifest.rowCounts,
      'digest': manifest.digest,
      'digestScopedRows': true,
      'omittedLocalWizardLinks': omittedLocalWizardLinks,
    });
  }

  DocumentReference<Map<String, dynamic>> _generation(
    String familyId,
    String childUid,
    String generationId,
  ) {
    for (final segment in [familyId, childUid, generationId]) {
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(segment)) {
        throw const FormatException('Invalid restore path');
      }
    }
    return _firestore.doc(
      'families/$familyId/childMealRestores/$childUid/generations/$generationId',
    );
  }

  static Digest _rowDigest(Map<String, Object?> row) {
    final keys = row.keys.toList()..sort();
    return sha256.convert(
      utf8.encode(jsonEncode({for (final key in keys) key: row[key]})),
    );
  }
}
