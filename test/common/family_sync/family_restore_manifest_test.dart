import 'package:diabeatthis/common/family_sync/family_restore_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const schema = 53;
  const source = 'child-source';
  const generation = 'export-1';
  final RestoreRows rows = {
    'meal': [
      {'id': 1, 'name': 'Lunch', 'notes': null},
      {'id': 2, 'name': 'Dinner', 'notes': 'Ł'},
    ],
    'meal_status_history': [],
  };

  FamilyRestoreManifest capture(RestoreRows input) =>
      FamilyRestoreManifest.capture(
        schemaVersion: schema,
        sourceId: source,
        generationId: generation,
        rows: input,
      );

  void verify(
    FamilyRestoreManifest manifest,
    RestoreRows input, {
    int expectedSchema = schema,
    String expectedSource = source,
    String expectedGeneration = generation,
  }) => manifest.verify(
    expectedSchemaVersion: expectedSchema,
    expectedSourceId: expectedSource,
    expectedGenerationId: expectedGeneration,
    expectedTables: {'meal', 'meal_status_history'},
    rows: input,
  );

  test('checksum is independent of document, field and table order', () {
    final manifest = capture(rows);
    verify(manifest, {
      'meal_status_history': [],
      'meal': [
        {'notes': 'Ł', 'name': 'Dinner', 'id': 2},
        {'name': 'Lunch', 'notes': null, 'id': 1},
      ],
    });
  });

  test('rejects incomplete, changed or mismatched generations', () {
    final manifest = capture(rows);
    expect(
      () => verify(manifest, {'meal': rows['meal']!}),
      throwsFormatException,
    );
    expect(
      () => verify(manifest, {
        ...rows,
        'meal': [rows['meal']!.first, rows['meal']!.first],
      }),
      throwsFormatException,
    );
    expect(
      () => verify(manifest, rows, expectedSchema: 54),
      throwsFormatException,
    );
    expect(
      () => verify(manifest, rows, expectedSource: 'old-source'),
      throwsFormatException,
    );
    expect(
      () => verify(manifest, rows, expectedGeneration: 'export-2'),
      throwsFormatException,
    );
  });

  test('rejects unsupported values before creating a receipt', () {
    expect(
      () => capture({
        'meal': [
          {'value': double.nan},
        ],
      }),
      throwsFormatException,
    );
  });

  test('rejects malformed manifest identity even when expectations match', () {
    final manifest = capture(rows);
    final malformed = FamilyRestoreManifest(
      formatVersion: manifest.formatVersion,
      schemaVersion: schema,
      sourceId: '',
      generationId: generation,
      rowCounts: manifest.rowCounts,
      digest: manifest.digest,
    );
    expect(
      () => verify(malformed, rows, expectedSource: ''),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Unexpected restore generation',
        ),
      ),
    );
  });
}
