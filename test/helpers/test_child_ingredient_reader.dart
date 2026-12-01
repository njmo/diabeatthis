import 'package:diabeatthis/common/family_sync/firestore_child_ingredient_reader.dart';

class TestChildIngredientReader implements ChildIngredientReader {
  TestChildIngredientReader({
    this.ownerUid = 'child',
    this.source,
    this.onPrefix,
    this.onEntity,
    this.onShortcuts,
    this.onPortions,
  });

  String ownerUid;
  final String Function()? source;
  final List<IngredientMirrorRow> Function(String, String?)? onPrefix;
  final IngredientMirrorRow? Function(String, Object)? onEntity;
  final List<IngredientMirrorRow> Function(int)? onShortcuts;
  final List<IngredientMirrorRow> Function(int, int)? onPortions;

  @override
  Future<IngredientMirrorRow> signal(String caregiverUid) async => {
    'ownerUid': ownerUid,
    'sourceId': source?.call() ?? 'source',
    'sequence': 1,
  };

  @override
  Future<IngredientMirrorRow> metadata() async => {
    'sourceId': source?.call() ?? 'source',
    'quickTreatmentEditable': true,
  };

  @override
  Future<IngredientMirrorRow?> entity(String kind, Object id) async =>
      onEntity?.call(kind, id);

  @override
  Future<List<IngredientMirrorRow>> prefix(
    String prefix, {
    String? after,
  }) async => onPrefix?.call(prefix, after) ?? const [];

  @override
  Future<List<IngredientMirrorRow>> portions(
    int id, {
    required int limit,
    bool includeDeleted = false,
  }) async => onPortions?.call(id, limit) ?? const [];

  @override
  Future<List<IngredientMirrorRow>> shortcuts({required int limit}) async =>
      onShortcuts?.call(limit) ?? const [];
}
