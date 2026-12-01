import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/model/activity.dart';
import '../../../../features/activity/data/providers/activity_provider.dart';
import '../models/collection_state.dart';
import 'collection_controller.dart';

class ActivitiesController implements CollectionController<Activity> {
  const ActivitiesController({
    required this.state,
    required this.open,
    this.onLoadMore,
    required this.onRetry,
  });
  @override
  final CollectionState<Activity> state;
  final void Function(Activity)? open;
  final void Function()? onLoadMore;
  final void Function() onRetry;
  @override
  void loadMore() => onLoadMore?.call();
  @override
  void retry() => onRetry();
}

final activityCatalogProvider = Provider.autoDispose
    .family<({CollectionState<Activity> state, void Function() retry}), int>((
      ref,
      limit,
    ) {
      final source = ref.watch(activityListStreamProvider);
      final items = source.value ?? const [];
      return (
        state: CollectionState(
          items: items.take(limit).toList(),
          loading: source.isLoading,
          failed: source.hasError,
          hasMore: items.length > limit,
        ),
        retry: () => ref.invalidate(activityListStreamProvider),
      );
    });
