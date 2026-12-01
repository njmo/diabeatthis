import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/drift/database_impl.dart' show ActivityScheduleData;
import '../../features/activity/data/drafts/activity_schedule_draft.dart';
import 'activity_catalog_repository.dart';

/// Source-scoped write port for changing an existing recurring rule.
/// Patient mode writes locally; caregiver mode submits a child-confirmed
/// proposal against the snapshot taken when the editor was opened.
abstract interface class ActivityScheduleEditRepository {
  Future<void> updateSchedule(
    ActivityScheduleData rule,
    ActivityScheduleDraft schedule,
    int? duration,
  );
}

final activityScheduleEditRepositoryProvider =
    Provider<ActivityScheduleEditRepository>((ref) {
      final repository = ref.watch(activityCatalogRepositoryProvider);
      if (repository is! ActivityScheduleEditRepository) {
        throw StateError('Schedule editing unavailable');
      }
      return repository as ActivityScheduleEditRepository;
    }, dependencies: [activityCatalogRepositoryProvider]);
