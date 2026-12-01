import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'ingredient_catalog_exception.dart';

typedef CatalogIndexRecord = Map<String, dynamic>;

const _languages = ['pl', 'en'];
const _stems = [
  'ziemniak',
  'kartof',
  'gotowan',
  'pieczon',
  'smazon',
  'brazow',
  'dusz',
  'grillowan',
  'makaron',
];
const _terms = {
  'ryzu': 'ryz',
  'ryzem': 'ryz',
  'ryzowy': 'ryzowy',
  'bialego': 'bial',
  'bialy': 'bial',
  'biala': 'bial',
  'biale': 'bial',
  'soli': 'sol',
};

String _normalize(String value) => unorm
    .nfkd(value.toLowerCase().replaceAll('ł', 'l'))
    .replaceAll(RegExp(r'\p{M}', unicode: true), '')
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim();

List<String> _tokens(String normalized) => [
  for (final word in normalized.split(' '))
    if (word.isNotEmpty) _stem(word),
];

String _stem(String word) {
  for (final prefix in _stems) {
    if (word.startsWith(prefix)) {
      return prefix == 'kartof' ? 'ziemniak' : prefix;
    }
  }
  return _terms[word] ?? word;
}

Object? _canonicalJson(Object? value) {
  if (value is List) return value.map(_canonicalJson).toList();
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonicalJson(value[key])};
  }
  return value;
}

String _digest(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(_canonicalJson(value)))).toString();

/// Immutable release verified against the publisher's manifest before use.
class CatalogSearchIndex {
  CatalogSearchIndex._(this.releaseId, this._records);

  factory CatalogSearchIndex.verify({
    required String releaseId,
    required CatalogIndexRecord manifest,
    required List<CatalogIndexRecord> chunks,
  }) {
    final recordCount = manifest['recordCount'];
    final chunkCount = manifest['chunkCount'];
    if (manifest['schemaVersion'] != 1 ||
        recordCount is! int ||
        recordCount < 0 ||
        recordCount > 10000 ||
        chunkCount is! int ||
        chunkCount < 1 ||
        chunkCount > 100 ||
        chunkCount != chunks.length) {
      throw const FormatException('Invalid catalog search release');
    }
    final records = <CatalogIndexRecord>[];
    for (final (position, chunk) in chunks.indexed) {
      if (chunk['position'] != position) {
        throw const FormatException('Invalid catalog chunk order');
      }
      records.addAll((chunk['entries'] as List).cast<CatalogIndexRecord>());
    }
    if (records.length != recordCount ||
        _digest(records) != manifest['sha256']) {
      throw const FormatException('Catalog search release checksum mismatch');
    }
    return CatalogSearchIndex._(
      releaseId,
      records.map(_CatalogRecord.new).toList(),
    );
  }

  final String releaseId;
  final List<_CatalogRecord> _records;

  CatalogIndexRecord search({
    required String query,
    required String languageCode,
    required int limit,
    String? cursor,
  }) {
    final language = languageCode.isEmpty ? 'pl' : languageCode;
    final normalized = _normalize(query);
    final terms = _tokens(normalized).toSet();
    if (!_languages.contains(language) ||
        query.length > 120 ||
        limit < 1 ||
        limit > 20 ||
        terms.length > 8 ||
        (cursor?.length ?? 0) > 1000) {
      throw const IngredientCatalogException(
        IngredientCatalogFailure.unavailable,
      );
    }
    if (normalized.length < 2) return _page(const []);
    final queryHash = _digest({'query': normalized, 'languageCode': language});
    final offset = _offset(cursor, queryHash);
    final matches = <({int score, CatalogIndexRecord item})>[];
    for (final row in _records) {
      final fields = row.fields[language]!;
      var score = 0;
      for (final term in terms) {
        var best = 0;
        for (final field in fields) {
          final weight = field.score(term);
          if (weight > best) best = weight;
        }
        if (best == 0) {
          score = 0;
          break;
        }
        score += best;
      }
      if (score == 0) continue;
      final title = fields.first.normalized;
      if (title == normalized) {
        score += 150;
      } else if (title.startsWith(normalized)) {
        score += 40;
      }
      matches.add((score: score, item: row.items[language]!));
    }
    matches.sort((a, b) {
      final score = b.score.compareTo(a.score);
      if (score != 0) return score;
      final length = (a.item['name'] as String).length.compareTo(
        (b.item['name'] as String).length,
      );
      if (length != 0) return length;
      return (a.item['identity']['sourceId'] as String).compareTo(
        b.item['identity']['sourceId'] as String,
      );
    });
    final end = offset + limit;
    return _page(
      matches.skip(offset).take(limit).map((row) => row.item).toList(),
      nextCursor: end < matches.length
          ? base64Url
                .encode(
                  utf8.encode(
                    jsonEncode({
                      'releaseId': releaseId,
                      'queryHash': queryHash,
                      'offset': end,
                    }),
                  ),
                )
                .replaceAll('=', '')
          : null,
    );
  }

  CatalogIndexRecord _page(
    List<CatalogIndexRecord> items, {
    String? nextCursor,
  }) => {'releaseId': releaseId, 'items': items, 'nextCursor': nextCursor};

  int _offset(String? cursor, String queryHash) {
    if (cursor == null || cursor.isEmpty) return 0;
    try {
      final data =
          jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(cursor))))
              as Map;
      if (data['releaseId'] != releaseId) {
        throw const IngredientCatalogException(
          IngredientCatalogFailure.staleCursor,
        );
      }
      final offset = data['offset'];
      if (data['queryHash'] != queryHash ||
          offset is! int ||
          offset < 0 ||
          offset > _records.length) {
        throw const FormatException();
      }
      return offset;
    } on IngredientCatalogException {
      rethrow;
    } catch (_) {
      throw const IngredientCatalogException(
        IngredientCatalogFailure.unavailable,
      );
    }
  }
}

class _SearchField {
  _SearchField(String text, this.weight) : normalized = _normalize(text) {
    terms = _tokens(normalized);
  }

  final String normalized;
  final int weight;
  late final List<String> terms;

  int score(String query) {
    if (terms.contains(query)) return weight * 3;
    return terms.any((term) => term.startsWith(query)) ? weight : 0;
  }
}

class _CatalogRecord {
  _CatalogRecord(CatalogIndexRecord row) {
    final sourceName = (row['name'] ?? row['englishName']) as String;
    final sourceLanguage = (row['languageCode'] ?? 'en') as String;
    if (!_languages.contains(sourceLanguage)) throw const FormatException();
    final translations = row['translations'] as Map?;
    for (final language in _languages) {
      final data = translations?[language] as Map?;
      final translation = language == sourceLanguage
          ? null
          : validCatalogTranslation(
              data == null ? null : Map<String, dynamic>.from(data),
              sourceName,
              assumeSourceName: row['name'] == null,
            );
      final name = (translation?['name'] ?? sourceName) as String;
      final details = translation?['details'] as String? ?? '';
      final weight = language == 'en'
          ? 10
          : translation != null || sourceLanguage == 'pl'
          ? 14
          : 4;
      fields[language] = [
        _SearchField(name, weight),
        for (final alias in (translation?['aliases'] as List? ?? const []))
          _SearchField(alias as String, 9),
        _SearchField(details, 2),
        _SearchField(sourceName, 4),
      ];
      items[language] = {
        'identity': {'source': 'firebase', 'sourceId': row['id']},
        'name': name,
        'details': details,
        'displayLanguageCode': translation == null ? sourceLanguage : language,
        'englishName': row['englishName'],
        'iconAssetPath': row['iconAssetPath'],
      };
    }
  }

  final fields = <String, List<_SearchField>>{};
  final items = <String, CatalogIndexRecord>{};
}

CatalogIndexRecord? validCatalogTranslation(
  CatalogIndexRecord? translation,
  Object? sourceName, {
  bool assumeSourceName = false,
}) {
  if (translation == null ||
      !const [
        'machine_translated',
        'reviewed',
      ].contains(translation['status']) ||
      (translation['sourceName'] ?? (assumeSourceName ? sourceName : null)) !=
          sourceName) {
    return null;
  }
  final name = translation['name'];
  return name is String && name.trim().isNotEmpty ? translation : null;
}
