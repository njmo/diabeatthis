import 'package:unorm_dart/unorm_dart.dart' as unorm;

String normalizeIngredientSearch(String input) =>
    _foldIngredientSearch(input).replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

List<String> ingredientSearchWords(String input) =>
    RegExp(r'[\p{L}\p{N}]+', unicode: true)
        .allMatches(
          unorm
              .nfkd(input.toLowerCase().replaceAll('ł', 'l'))
              .replaceAll(RegExp(r'\p{M}', unicode: true), ''),
        )
        .map((match) => match.group(0)!)
        .toList();

String _foldIngredientSearch(String input) {
  const replacements = <String, String>{
    'ą': 'a',
    'ć': 'c',
    'ę': 'e',
    'ł': 'l',
    'ń': 'n',
    'ó': 'o',
    'ś': 's',
    'ź': 'z',
    'ż': 'z',
    'á': 'a',
    'à': 'a',
    'ä': 'a',
    'â': 'a',
    'ã': 'a',
    'å': 'a',
    'č': 'c',
    'ç': 'c',
    'é': 'e',
    'è': 'e',
    'ë': 'e',
    'ê': 'e',
    'í': 'i',
    'ì': 'i',
    'ï': 'i',
    'î': 'i',
    'ñ': 'n',
    'ö': 'o',
    'ô': 'o',
    'õ': 'o',
    'ú': 'u',
    'ù': 'u',
    'ü': 'u',
    'û': 'u',
  };
  var value = input.toLowerCase();
  replacements.forEach((from, to) {
    value = value.replaceAll(from, to);
  });
  return value.replaceAll(RegExp(r'\p{M}', unicode: true), '');
}
