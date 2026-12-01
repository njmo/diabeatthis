import '../domain/activity_catalog_reader.dart';
import '../domain/model/activity.dart' as domain;
import 'database_impl.dart';
import 'mappers/activity_drift_mapper.dart';

class DriftActivityCatalogReader implements ActivityCatalogReader {
  const DriftActivityCatalogReader(this._database);

  final DatabaseImpl _database;

  @override
  Stream<List<domain.Activity>> watchActivityCatalog({
    required int limit,
  }) async* {
    RangeError.checkValueInInterval(
      limit,
      1,
      ActivityCatalogReader.maxPageSize,
    );
    yield* _database.activityDao
        .watchActivities(limit: limit)
        .map((rows) => rows.toDomainList());
  }

  @override
  Stream<domain.Activity?> watchActivity(int id) async* {
    if (id < 1) throw ArgumentError.value(id, 'id');
    yield* _database.activityDao
        .watchActivityById(id)
        .map((row) => row?.toDomain());
  }
}
