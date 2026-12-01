import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_search_index.dart';
import 'ingredient_catalog_exception.dart';

/// Loads public catalog facts and localized display fields.
class FirestoreCatalogDetails {
  const FirestoreCatalogDetails(this.firestore);

  final FirebaseFirestore firestore;

  Future<Map<String, dynamic>> read(String sourceId, String language) async {
    if (!const ['pl', 'en'].contains(language)) {
      throw ArgumentError.value(language, 'languageCode');
    }
    final item = firestore.doc('common/ingredients/items/$sourceId');
    const server = GetOptions(source: Source.server);
    late final List<DocumentSnapshot<Map<String, dynamic>>> documents;
    try {
      documents = await Future.wait([
        item.get(server),
        item.collection('translations').doc(language).get(server),
        if (language != 'en')
          item.collection('translations').doc('en').get(server),
      ]);
    } on FirebaseException catch (error) {
      throw IngredientCatalogException(
        const ['permission-denied', 'unauthenticated'].contains(error.code)
            ? IngredientCatalogFailure.unauthorized
            : IngredientCatalogFailure.unavailable,
      );
    }
    final food = documents.first.data();
    if (food == null) {
      throw const IngredientCatalogException(IngredientCatalogFailure.notFound);
    }
    final sourceLanguage = food['languageCode'] ?? 'en';
    if (sourceLanguage != 'en' && sourceLanguage != 'pl') {
      throw const IngredientCatalogException(
        IngredientCatalogFailure.invalidResponse,
      );
    }
    final sourceName = food['name'];
    final localized = sourceLanguage == language
        ? null
        : validCatalogTranslation(documents[1].data(), sourceName);
    final english = sourceLanguage == 'en'
        ? sourceName
        : validCatalogTranslation(documents.last.data(), sourceName)?['name'];
    return {
      'identity': {'source': 'firebase', 'sourceId': sourceId},
      'ingredient': food,
      'display': {
        'name': localized?['name'] ?? sourceName,
        'details': localized?['details'] ?? '',
        'languageCode': localized == null ? sourceLanguage : language,
      },
      'englishName': english,
    };
  }
}
