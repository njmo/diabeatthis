import 'ingredient_match_score.dart';
import 'ingredient_search_normalizer.dart';

/// Finds all query words across a saved ingredient's name, brand and alias.
/// Exact names come first, even when the caller can only show a few results.
List<T> rankLocalIngredients<T>(
  Iterable<T> rows,
  String query, {
  required String Function(T) name,
  required String? Function(T) brand,
  required int limit,
  String? Function(T)? englishName,
  bool includePartialMatches = false,
}) {
  if (limit <= 0) return [];
  final terms = ingredientSearchWords(query);
  if (terms.isEmpty) return rows.take(limit).toList();
  final phrase = terms.join(' ');
  final ranked = <({T row, double rank, int index})>[];
  for (final (index, row) in rows.indexed) {
    final title = name(row);
    final maker = brand(row) ?? '';
    final alias = englishName?.call(row) ?? '';
    final nameWords = ingredientSearchWords(title);
    final normalizedName = nameWords.join(' ');
    final words = [
      ...nameWords,
      ...ingredientSearchWords(maker),
      ...ingredientSearchWords(alias),
    ];
    bool matchesPrefixes(List<String> haystack) =>
        terms.every((term) => haystack.any((word) => word.startsWith(term)));
    final rank = switch (normalizedName) {
      _ when normalizedName == phrase => 5.0,
      _ when normalizedName.startsWith(phrase) => 4.0,
      _ when matchesPrefixes(nameWords) => 3.0,
      _ when matchesPrefixes(words) => 2.0,
      _ when terms.every((term) => words.any((word) => word.contains(term))) =>
        1.5,
      _ when includePartialMatches => ingredientMatchScore(
        query,
        '$title $maker $alias',
      ),
      _ => 0.0,
    };
    if (rank >= .5) ranked.add((row: row, rank: rank, index: index));
  }
  ranked.sort((a, b) {
    final byRank = b.rank.compareTo(a.rank);
    return byRank == 0 ? a.index.compareTo(b.index) : byRank;
  });
  return ranked.take(limit).map((match) => match.row).toList();
}
