import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/database.dart';
import '../../../core/domain/model/ingredient.dart';
import '../../../core/drift/providers/database_provider.dart';
import '../data/drafts/ingredient_draft.dart';

final createIngredientUseCaseProvider = Provider<CreateIngredientUseCase>(
  (ref) => CreateIngredientUseCase(ref.watch(primaryDatabaseProvider)),
  dependencies: [primaryDatabaseProvider],
);

class CreateIngredientUseCase {
  const CreateIngredientUseCase(this.database);

  final Database database;

  Future<Ingredient> call(IngredientDraft draft) =>
      database.createIngredient(draft);
}
