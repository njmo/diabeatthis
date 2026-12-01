import '../../core/domain/model/activity.dart';
import '../../core/domain/model/ingredient.dart';
import 'presentation/models/family_ingredient_view.dart';

List<Activity> familyActivityCatalog(Iterable<Map<String, dynamic>> rows) =>
    rows
        .where((row) => row['kind'] == 'activities' && row['deleted'] != true)
        .map((row) {
          final payload = row['payload'] as Map;
          return Activity(
            id: payload['id'] as int,
            name: payload['name'] as String,
            percentagePre: payload['percentage_pre'] as int? ?? 0,
            percentagePost: payload['percentage_post'] as int? ?? 0,
            durationMinutes: payload['duration_minutes'] as int?,
          );
        })
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));

List<Ingredient> familyIngredientCatalog(
  Iterable<Map<String, dynamic>> rows, {
  String query = '',
}) {
  final search = query.trim().toLowerCase();
  return rows
      .where((row) => row['kind'] == 'ingredients' && row['deleted'] != true)
      .map(familyIngredientView)
      .where(
        (item) =>
            '${item.name} ${item.brand ?? ''}'.toLowerCase().contains(search),
      )
      .toList()
    ..sort((a, b) => a.name.compareTo(b.name));
}
