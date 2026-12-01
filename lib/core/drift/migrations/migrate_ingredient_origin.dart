import '../database_impl.dart';

const createIngredientOriginTable = '''
CREATE TABLE IF NOT EXISTS ingredient_origin (
  ingredient_id INTEGER NOT NULL PRIMARY KEY REFERENCES ingredient(id) ON DELETE CASCADE,
  source TEXT NOT NULL CHECK (source IN ('local', 'firebase')),
  source_id TEXT NOT NULL CHECK (length(trim(source_id)) > 0),
  source_revision TEXT,
  english_name TEXT,
  display_language_code TEXT,
  source_snapshot_json TEXT,
  creation_method TEXT NOT NULL DEFAULT 'user' CHECK (creation_method IN ('user', 'catalog_mirror', 'catalog_copy', 'photo_reference')),
  reference_scope TEXT CHECK (reference_scope IN ('component', 'whole_plate')),
  provenance_json TEXT,
  copied_from_json TEXT,
  confidence_origin TEXT NOT NULL DEFAULT 'user_assessed'
    CHECK (confidence_origin IN ('user_assessed', 'unassessed')),
  CHECK ((source = 'local' AND source_id = CAST(ingredient_id AS TEXT)) OR source = 'firebase'),
  CHECK ((source = 'firebase' AND creation_method = 'catalog_mirror' AND source_revision IS NOT NULL AND source_snapshot_json IS NOT NULL)
    OR (source = 'local' AND creation_method IN ('user', 'catalog_copy', 'photo_reference'))),
  CHECK (creation_method <> 'catalog_copy' OR copied_from_json IS NOT NULL),
  CHECK (creation_method <> 'photo_reference' OR (reference_scope IS NOT NULL AND provenance_json IS NOT NULL)),
  UNIQUE (source, source_id)
);
''';

const backfillLocalIngredientOrigins = """
INSERT INTO ingredient_origin(ingredient_id, source, source_id, confidence_origin)
SELECT id, 'local', CAST(id AS TEXT), 'user_assessed' FROM ingredient
WHERE NOT EXISTS (SELECT 1 FROM ingredient_origin WHERE ingredient_id = ingredient.id)
""";

Future<void> migrateIngredientOrigin(DatabaseImpl db) async {
  await db.customStatement(createIngredientOriginTable);
  await db.customStatement(backfillLocalIngredientOrigins);
}
