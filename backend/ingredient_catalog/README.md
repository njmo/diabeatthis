# Ingredient catalog reads

The SDK client reads the active search release and its immutable chunks from
Firestore. It validates the release checksum, uses both published languages in
the same cache, and checks the active release once a minute. Product details come
from USDA item documents and their English and Polish translations. These catalog
reads work without a Firebase Authentication account. Firestore App Check
enforcement, if enabled, applies at the Firestore service level.

## Publication and tests

The catalog uses direct Firestore reads in the shared Flutter view. The
former callables `searchIngredients` and `getCatalogIngredient` are removed from
this repository and its Firebase deployment configuration.

The Node helpers remain in use by the catalog publication and verification tools.

```sh
node --test backend/ingredient_catalog/test/*.test.cjs
```

See [catalog architecture](../../docs/ingredient-catalog-architecture.md).

### Source language

New index entries retain `name` and `languageCode` (`pl` or `en`). Missing
`languageCode` means English only for compatibility with existing USDA records.
Translation rows carry `ingredientId`, `languageCode` (legacy default: `pl`),
`sourceName`, `name`, optional `aliases`/`details`, and a reviewed or machine-translated
status. A translation is never required for a source name to be searchable.
Search and detail responses share the same display selection: requested translation,
then the original name with its actual language. Nutrition and source identity do not
change with the display language. Missing English translations remain null rather
than labelling a Polish name as English. Existing version-one search releases remain
readable. The local mirror snapshot retains the original name separately.

This change does not publish data or enable manufacturer/OFF ingestion. Identity
validation still permits only the deployed USDA namespace; index building rejects
other identities so an unpublished namespace cannot break search in current clients.
Before importing additional sources, extend identity validation consistently in the
backend, app repository and mirror store, and verify the importer nutrition contract.
