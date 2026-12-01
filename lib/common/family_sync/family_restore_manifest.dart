import 'dart:convert';

import 'package:crypto/crypto.dart';

typedef RestoreRows = Map<String, List<Map<String, Object?>>>;

/// Integrity receipt for a caller-selected set of child export tables.
/// The caller must obtain the receipt and rows from the authorized source.
class FamilyRestoreManifest {
  FamilyRestoreManifest({
    required this.formatVersion,
    required this.schemaVersion,
    required this.sourceId,
    required this.generationId,
    required Map<String, int> rowCounts,
    required this.digest,
  }) : rowCounts = Map.unmodifiable(rowCounts);

  static const currentFormatVersion = 1;

  final int formatVersion;
  final int schemaVersion;
  final String sourceId;
  final String generationId;
  final Map<String, int> rowCounts;
  final String digest;

  factory FamilyRestoreManifest.capture({
    required int schemaVersion,
    required String sourceId,
    required String generationId,
    required RestoreRows rows,
  }) {
    if (schemaVersion <= 0 || sourceId.isEmpty || generationId.isEmpty) {
      throw const FormatException('Invalid restore generation identity');
    }
    final counts = {
      for (final entry in rows.entries) entry.key: entry.value.length,
    };
    return FamilyRestoreManifest(
      formatVersion: currentFormatVersion,
      schemaVersion: schemaVersion,
      sourceId: sourceId,
      generationId: generationId,
      rowCounts: counts,
      digest: _digest(schemaVersion, sourceId, generationId, rows),
    );
  }

  /// Confirms that received rows match the completed generation.
  /// Foreign keys and the supported field set still need staging validation.
  void verify({
    required int expectedSchemaVersion,
    required String expectedSourceId,
    required String expectedGenerationId,
    required Set<String> expectedTables,
    required RestoreRows rows,
  }) {
    if (formatVersion != currentFormatVersion ||
        schemaVersion <= 0 ||
        sourceId.isEmpty ||
        generationId.isEmpty ||
        schemaVersion != expectedSchemaVersion ||
        sourceId != expectedSourceId ||
        generationId != expectedGenerationId) {
      throw const FormatException('Unexpected restore generation');
    }
    if (expectedTables.isEmpty ||
        rowCounts.length != expectedTables.length ||
        rows.length != expectedTables.length ||
        expectedTables.any(
          (table) =>
              !rows.containsKey(table) ||
              rowCounts[table] != rows[table]!.length,
        )) {
      throw const FormatException('Incomplete restore generation');
    }
    if (digest != _digest(schemaVersion, sourceId, generationId, rows)) {
      throw const FormatException('Restore generation checksum mismatch');
    }
  }

  static String _digest(
    int schemaVersion,
    String sourceId,
    String generationId,
    RestoreRows rows,
  ) {
    final tables = rows.keys.toList()..sort();
    final canonical = [
      currentFormatVersion,
      schemaVersion,
      sourceId,
      generationId,
      for (final table in tables)
        [table, (rows[table]!.map(_encodeRow).toList()..sort())],
    ];
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  static String _encodeRow(Map<String, Object?> row) {
    final fields = row.keys.toList()..sort();
    return jsonEncode([
      for (final field in fields) [field, _encodeValue(row[field])],
    ]);
  }

  static Object? _encodeValue(Object? value) => switch (value) {
    null || String() || bool() => value,
    int() when value >= -9007199254740991 && value <= 9007199254740991 => [
      'int',
      value.toString(),
    ],
    double() when value.isFinite => ['real', value.toString()],
    _ => throw const FormatException('Unsupported restore value'),
  };
}
