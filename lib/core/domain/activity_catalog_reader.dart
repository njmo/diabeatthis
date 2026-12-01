import 'model/activity.dart';

/// Read access to activity definitions, independently of editing or scheduling.
abstract interface class ActivityCatalogReader {
  static const maxPageSize = 50;

  Stream<List<Activity>> watchActivityCatalog({required int limit});
  Stream<Activity?> watchActivity(int id);
}
