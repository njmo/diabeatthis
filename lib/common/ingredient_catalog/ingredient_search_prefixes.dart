import 'ingredient_search_normalizer.dart';

List<String> ingredientSearchPrefixes(Map<String, dynamic> payload) {
  final words = [
    ...ingredientSearchWords(payload['name']?.toString() ?? ''),
    ...ingredientSearchWords(payload['brand']?.toString() ?? ''),
  ];
  final prefixes = <String>{};
  for (final word in words.take(40)) {
    final letters = word.runes.take(32).toList();
    for (var length = 2; length <= letters.length; length++) {
      prefixes.add(String.fromCharCodes(letters.take(length)));
    }
  }
  return prefixes.toList();
}
